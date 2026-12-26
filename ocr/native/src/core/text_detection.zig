// Copyright (C) 2026 Fleey
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

const std = @import("std");
const geometry = @import("geometry.zig");
const Point = geometry.Point;
const Quad = geometry.Quad;

pub const Params = struct {
    thresh: f32,
    box_thresh: f32,
    /// Expansion of each box, as a multiple of its area over its perimeter.
    unclip_ratio: f32,
    /// Only the first max_candidates components proceed to box fitting.
    max_candidates: u32,
};

const min_size = 3;

pub const Box = struct {
    quad: Quad,
    score: f32,
    tile: u32 = 0,
};

pub const Workspace = struct {
    runs: std.ArrayList(Run) = .empty,
    parent: std.ArrayList(u32) = .empty,
    component: std.ArrayList(u32) = .empty,
    offsets: std.ArrayList(u32) = .empty,
    points: std.ArrayList(Point) = .empty,
    hull: std.ArrayList(Point) = .empty,
    lines: std.ArrayList(Line) = .empty,

    pub fn deinit(self: *Workspace, gpa: std.mem.Allocator) void {
        self.runs.deinit(gpa);
        self.parent.deinit(gpa);
        self.component.deinit(gpa);
        self.offsets.deinit(gpa);
        self.points.deinit(gpa);
        self.hull.deinit(gpa);
        self.lines.deinit(gpa);
    }
};

const Run = struct { y: u32, x0: u32, x1: u32 };

/// Appends the boxes found in `prob` (row-major, `width` × `height`) to `out`, in map
/// coordinates. Returns true if `max_candidates` cut the search short.
pub fn findBoxes(
    gpa: std.mem.Allocator,
    ws: *Workspace,
    prob: []const f32,
    width: u32,
    height: u32,
    params: Params,
    out: *std.ArrayList(Box),
) !bool {
    try labelRuns(gpa, ws, prob, width, height, params.thresh);
    const runs = ws.runs.items;
    const roots = ws.parent.items;

    try ws.component.resize(gpa, runs.len);
    @memset(ws.component.items, std.math.maxInt(u32));
    ws.offsets.clearRetainingCapacity();
    try ws.offsets.append(gpa, 0);
    var count: u32 = 0;
    for (runs, 0..) |_, i| {
        const r = find(roots, @intCast(i));
        if (ws.component.items[r] == std.math.maxInt(u32)) {
            ws.component.items[r] = count;
            count += 1;
            if (count <= params.max_candidates) try ws.offsets.append(gpa, 0);
        }
        const c = ws.component.items[r];
        if (c < params.max_candidates) ws.offsets.items[c + 1] += 1;
    }
    const truncated = count > params.max_candidates;
    const kept = @min(count, params.max_candidates);

    // The run endpoints suffice for the convex hull.
    var total: u32 = 0;
    // Each write cursor finishes at the start of the next component.
    const cursor = ws.offsets.items[1..];
    for (cursor) |*o| {
        const n = o.*;
        o.* = total;
        total += 2 * n;
    }
    try ws.points.resize(gpa, total);
    for (runs, 0..) |run, i| {
        const c = ws.component.items[find(roots, @intCast(i))];
        if (c >= kept) continue;
        const y: f32 = @floatFromInt(run.y);
        ws.points.items[cursor[c]] = .{ .x = @floatFromInt(run.x0), .y = y };
        ws.points.items[cursor[c] + 1] = .{ .x = @floatFromInt(run.x1), .y = y };
        cursor[c] += 2;
    }

    for (0..kept) |c| {
        const pts = ws.points.items[ws.offsets.items[c]..ws.offsets.items[c + 1]];
        try ws.hull.resize(gpa, pts.len + 1);
        const rect = geometry.minAreaRect(pts, ws.hull.items);
        if (rect.shortSide() < min_size) continue;
        const score = boxScore(prob, width, height, rect.quad);
        if (score < params.box_thresh) continue;
        const area = rect.width * rect.height;
        const perimeter = 2 * (rect.width + rect.height);
        const grown = rect.grow(area * params.unclip_ratio / perimeter);
        if (grown.shortSide() < min_size + 2) continue;
        try out.append(gpa, .{ .quad = grown.quad, .score = score });
    }
    return truncated;
}

/// Finds horizontal runs above `thresh` and joins 8-connected runs of adjacent rows.
fn labelRuns(gpa: std.mem.Allocator, ws: *Workspace, prob: []const f32, width: u32, height: u32, thresh: f32) !void {
    ws.runs.clearRetainingCapacity();
    ws.parent.clearRetainingCapacity();
    var prev_start: usize = 0;
    var prev_end: usize = 0;
    for (0..height) |y| {
        const row = prob[y * width ..][0..width];
        const start = ws.runs.items.len;
        // Runs of both rows are sorted by x, so a cursor skips previous runs left of the new one.
        var scan = prev_start;
        var x: u32 = 0;
        while (x < width) {
            while (x < width and !(row[x] > thresh)) x += 1;
            if (x == width) break;
            const x0 = x;
            while (x < width and row[x] > thresh) x += 1;
            const id: u32 = @intCast(ws.runs.items.len);
            try ws.runs.append(gpa, .{ .y = @intCast(y), .x0 = x0, .x1 = x - 1 });
            try ws.parent.append(gpa, id);
            while (scan < prev_end and ws.runs.items[scan].x1 + 1 < x0) scan += 1;
            var j = scan;
            while (j < prev_end and ws.runs.items[j].x0 <= x) : (j += 1) _ = union_(ws.parent.items, id, @intCast(j));
        }
        prev_start = start;
        prev_end = ws.runs.items.len;
    }
}

fn find(parent: []u32, i: u32) u32 {
    var r = i;
    while (parent[r] != r) r = parent[r];
    var j = i;
    while (parent[j] != r) {
        const next = parent[j];
        parent[j] = r;
        j = next;
    }
    return r;
}

fn union_(parent: []u32, a: u32, b: u32) bool {
    const ra = find(parent, a);
    const rb = find(parent, b);
    if (ra == rb) return false;
    parent[@max(ra, rb)] = @min(ra, rb);
    return true;
}

fn boxScore(prob: []const f32, width: u32, height: u32, q: Quad) f32 {
    const b = geometry.quadBounds(q);
    const x0: u32 = @intFromFloat(std.math.clamp(@floor(b.x0), 0, @as(f32, @floatFromInt(width - 1))));
    const x1: u32 = @intFromFloat(std.math.clamp(@ceil(b.x1), 0, @as(f32, @floatFromInt(width - 1))));
    const y0: u32 = @intFromFloat(std.math.clamp(@floor(b.y0), 0, @as(f32, @floatFromInt(height - 1))));
    const y1: u32 = @intFromFloat(std.math.clamp(@ceil(b.y1), 0, @as(f32, @floatFromInt(height - 1))));
    var sum: f64 = 0;
    var n: u64 = 0;
    var y = y0;
    while (y <= y1) : (y += 1) {
        const span = scanline(q, @floatFromInt(y)) orelse continue;
        const a: u32 = @intFromFloat(std.math.clamp(@round(span[0]), @as(f32, @floatFromInt(x0)), @as(f32, @floatFromInt(x1))));
        const e: u32 = @intFromFloat(std.math.clamp(@round(span[1]), @as(f32, @floatFromInt(x0)), @as(f32, @floatFromInt(x1))));
        for (prob[y * width + a .. y * width + e + 1]) |p| sum += p;
        n += e - a + 1;
    }
    return if (n == 0) 0 else @floatCast(sum / @as(f64, @floatFromInt(n)));
}

/// The x extent where the horizontal line at `y` crosses the convex quad, if it does.
fn scanline(q: Quad, y: f32) ?[2]f32 {
    var lo = std.math.inf(f32);
    var hi = -std.math.inf(f32);
    for (0..4) |i| {
        const a = q[i];
        const b = q[(i + 1) % 4];
        if ((y < @min(a.y, b.y)) or (y > @max(a.y, b.y))) continue;
        if (a.y == b.y) {
            lo = @min(lo, @min(a.x, b.x));
            hi = @max(hi, @max(a.x, b.x));
        } else {
            const x = a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y);
            lo = @min(lo, x);
            hi = @max(hi, x);
        }
    }
    return if (lo <= hi) .{ lo, hi } else null;
}

const Line = struct {
    centre: Point,
    axis: Point,
    length: f32,
    height: f32,
    next: u32, // Circular list of the original boxes in this line.
    split: bool = false,
    covered: bool = false,

    fn init(quad: Quad, index: u32) Line {
        const line = geometry.orientLine(quad);
        const q = line.quad;
        return .{
            .centre = .{ .x = (q[0].x + q[2].x) / 2, .y = (q[0].y + q[2].y) / 2 },
            .axis = .{ .x = q[1].x - q[0].x, .y = q[1].y - q[0].y },
            .length = line.width,
            .height = line.height,
            .next = index,
        };
    }

    fn join(lines: []Line, parent: []u32, i: usize, j: usize, comptime kind: enum { overlap, continuation }) bool {
        const line, const part = if (lines[i].length > lines[j].length)
            .{ &lines[i], &lines[j] }
        else
            .{ &lines[j], &lines[i] };
        const dx = part.centre.x - line.centre.x;
        const dy = part.centre.y - line.centre.y;
        const distance_sq = dx * dx + dy * dy;
        const height = @min(line.height, part.height);
        const margin = height / 4;
        const reach = (line.length + part.length) / 2 + (if (kind == .overlap) -margin else margin / 2);
        if (distance_sq > reach * reach) return false;
        const offset = @abs(dx * line.axis.y - dy * line.axis.x);
        if (kind == .overlap) {
            if (offset > line.length * line.height / 2) return false;
            // A clipped glyph can look vertical even in a horizontal line.
            if (part.length <= line.height) {
                const inset = (line.length - part.length) / 2;
                if (distance_sq <= inset * inset and offset <= line.length * (line.height - part.height) / 2) {
                    part.covered = true;
                    return false;
                }
            }
            if (@abs(dx * part.axis.y - dy * part.axis.x) > part.length * part.height / 2) return false;
        } else {
            // Use the longer fragment's tilt to compare top and bottom edges.
            if (offset > line.length * (height - @abs(line.height - part.height)) / 2) return false;
        }

        const dot = line.axis.x * part.axis.x + line.axis.y * part.axis.y;
        if (@abs(dot) <= @cos(std.math.degreesToRadians(20.0)) * line.length * part.length) return false;
        if (kind == .overlap and distance_sq > margin * margin) {
            line.split = true;
            part.split = true;
        }
        if (!union_(parent, @intCast(i), @intCast(j))) return false;
        std.mem.swap(u32, &lines[i].next, &lines[j].next);
        return true;
    }
};

/// Input boxes are contiguous per tile. Fit each line once, after grouping.
pub fn mergeAcrossTiles(gpa: std.mem.Allocator, ws: *Workspace, boxes: *std.ArrayList(Box)) !void {
    const items = boxes.items;
    try ws.lines.resize(gpa, items.len);
    try ws.parent.resize(gpa, items.len);
    const lines = ws.lines.items;
    const parent = ws.parent.items;
    for (items, 0..) |box, i| {
        lines[i] = Line.init(box.quad, @intCast(i));
        parent[i] = @intCast(i);
    }

    var start: usize = 0;
    while (start < items.len) {
        var end = start + 1;
        while (end < items.len and items[end].tile == items[start].tile) end += 1;
        const tile = lines[start..end];
        for (start..end) |i| {
            for (end..items.len) |j| _ = Line.join(lines, parent, i, j, .overlap);
        }

        // Only a split across tiles justifies joining neighbours in the same tile.
        const queue = &ws.component;
        queue.clearRetainingCapacity();
        for (tile, start..) |a, i| if (a.split) try queue.append(gpa, @intCast(i));
        var cursor: usize = 0;
        while (cursor < queue.items.len) : (cursor += 1) {
            const i = queue.items[cursor];
            for (tile, start..) |b, j| {
                if (b.next != j or b.covered) continue;
                if (Line.join(lines, parent, i, j, .continuation)) try queue.append(gpa, @intCast(j));
            }
        }
        start = end;
    }

    // The root has the smallest index, so writes stay behind unread boxes.
    var kept: usize = 0;
    for (items, 0..) |box, i| {
        if (parent[i] != i) continue;
        var merged = box;
        if (lines[i].next != i) {
            ws.points.clearRetainingCapacity();
            var j = i;
            while (true) {
                try ws.points.appendSlice(gpa, &items[j].quad);
                merged.score = @max(merged.score, items[j].score);
                j = lines[j].next;
                if (j == i) break;
            }
            try ws.hull.resize(gpa, ws.points.items.len + 1);
            merged.quad = geometry.minAreaRect(ws.points.items, ws.hull.items).quad;
        } else if (lines[i].covered) continue;
        items[kept] = merged;
        kept += 1;
    }
    boxes.shrinkRetainingCapacity(kept);
}

/// Tile (c, r) starts at (c * step_x, r * step_y) in detector pixels.
pub const Tiling = struct {
    scale: f32,
    columns: u32,
    rows: u32,
    step_x: u32,
    step_y: u32,

    pub fn count(self: Tiling) u32 {
        return self.columns * self.rows;
    }

    pub fn tileToView(self: Tiling, index: u32) geometry.Matrix {
        const ox: f32 = @floatFromInt((index % self.columns) * self.step_x);
        const oy: f32 = @floatFromInt((index / self.columns) * self.step_y);
        const inv = 1 / self.scale;
        return geometry.Matrix.scaleTranslate(inv, inv, ox * inv, oy * inv);
    }
};

pub fn tileToFit(view_width: u32, view_height: u32, tile_width: u32, tile_height: u32) Tiling {
    const sx = @as(f32, @floatFromInt(tile_width)) / @as(f32, @floatFromInt(view_width));
    const sy = @as(f32, @floatFromInt(tile_height)) / @as(f32, @floatFromInt(view_height));
    return .{ .scale = @min(sx, sy), .columns = 1, .rows = 1, .step_x = tile_width, .step_y = tile_height };
}

pub fn tileForPage(view_width: u32, view_height: u32, tile_width: u32, tile_height: u32) Tiling {
    const w: f32 = @floatFromInt(view_width);
    const h: f32 = @floatFromInt(view_height);
    var scale = @max(1, 736 / @min(w, h));
    scale = @min(scale, 4000 / @max(w, h));
    const overlap_x = tile_width / 5;
    const overlap_y = tile_height / 5;
    const step_x = tile_width - overlap_x;
    const step_y = tile_height - overlap_y;
    const span = struct {
        fn tiles(extent: f32, tile: u32, overlap: u32, step: u32) u32 {
            const e: u32 = @intFromFloat(@ceil(extent));
            return if (e <= tile) 1 else (e - overlap + step - 1) / step;
        }
    }.tiles;
    return .{
        .scale = scale,
        .columns = span(w * scale, tile_width, overlap_x, step_x),
        .rows = span(h * scale, tile_height, overlap_y, step_y),
        .step_x = step_x,
        .step_y = step_y,
    };
}

fn testBox(tile: u32, x: f32, y: f32) Box {
    return .{ .tile = tile, .score = 1, .quad = .{
        .{ .x = x, .y = y },            .{ .x = x + 100, .y = y },
        .{ .x = x + 100, .y = y + 20 }, .{ .x = x, .y = y + 20 },
    } };
}

test "each box keeps its tile when another row merges" {
    const gpa = std.testing.allocator;
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    var storage = [_]Box{ testBox(0, 500, 10), testBox(1, 520, 10), testBox(1, 970, 60), testBox(2, 1030, 60) };
    var boxes = std.ArrayList(Box).initBuffer(&storage);
    boxes.items.len = storage.len;
    try mergeAcrossTiles(gpa, &ws, &boxes);
    try std.testing.expectEqual(2, boxes.items.len);
    try std.testing.expectApproxEqAbs(@as(f32, 160), geometry.quadSize(boxes.items[1].quad).width, 0.01);

    storage = .{ testBox(0, 500, 10), testBox(1, 520, 10), testBox(2, 1040, 60), testBox(2, 1130, 60) };
    boxes.items.len = storage.len;
    try mergeAcrossTiles(gpa, &ws, &boxes);
    try std.testing.expectEqual(3, boxes.items.len);
}

fn detection(tile: u32, score: f32, xy: [8]f32) Box {
    var quad: Quad = undefined;
    for (&quad, 0..) |*p, i| p.* = .{ .x = xy[2 * i], .y = xy[2 * i + 1] };
    return .{ .tile = tile, .score = score, .quad = quad };
}

test "a diagonal watermark stays separate from both ends of a split number" {
    const gpa = std.testing.allocator;
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    // Issue #25, two fragments per tile.
    const digits = [_]Box{
        detection(6, 0.83, .{ 224, 1118, 424, 1097, 438, 1234, 238, 1255 }),
        detection(6, 0.81, .{ 384, 1111, 645, 1102, 649, 1241, 389, 1249 }),
        detection(7, 0.77, .{ 486, 1124, 662, 1089, 689, 1224, 514, 1259 }),
        detection(7, 0.73, .{ 683, 1124, 948, 1102, 958, 1229, 693, 1251 }),
    };
    const watermark = detection(4, 0.9, .{ 672, 1117, 788, 1048, 818, 1099, 702, 1167 });
    var points = digits[0].quad ++ digits[1].quad ++ digits[2].quad ++ digits[3].quad;
    var hull: [points.len + 1]Point = undefined;
    const expected = geometry.minAreaRect(&points, &hull).quad;
    for ([_]bool{ false, true }) |reverse| {
        var storage = digits ++ .{watermark};
        if (reverse) std.mem.reverse(Box, &storage);
        var boxes = std.ArrayList(Box).initBuffer(&storage);
        boxes.items.len = storage.len;
        try mergeAcrossTiles(gpa, &ws, &boxes);
        try std.testing.expectEqual(2, boxes.items.len);
        const number = boxes.items[@intFromBool(reverse)];
        try std.testing.expectEqual(watermark, boxes.items[@intFromBool(!reverse)]);
        try std.testing.expectEqual(@as(f32, 0.83), number.score);
        try std.testing.expectEqual(expected, number.quad);
    }
}

test "a line can extend two fragments past the tile overlap" {
    const gpa = std.testing.allocator;
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    // Issue #25 with the first 192 columns cropped. Only the right end overlaps tile 5.
    const middle = detection(4, 0.76, .{ 192, 1106, 495, 1092, 502, 1240, 199, 1254 });
    const left = detection(4, 0.83, .{ 35, 1114, 227, 1097, 239, 1237, 47, 1254 });
    const end = detection(4, 0.62, .{ 487, 1157, 606, 1112, 641, 1204, 522, 1249 });
    const mark = detection(4, 0.77, .{ 316, 1264, 463, 1190, 484, 1233, 337, 1307 });
    const right = detection(5, 0.79, .{ 499, 1120, 758, 1096, 770, 1234, 512, 1257 });
    var storage = [_]Box{ middle, left, end, mark, right };
    var boxes = std.ArrayList(Box).initBuffer(&storage);
    boxes.items.len = storage.len;
    try mergeAcrossTiles(gpa, &ws, &boxes);
    try std.testing.expectEqual(2, boxes.items.len);
    try std.testing.expectEqual(mark, boxes.items[1]);
    const bounds = geometry.quadBounds(boxes.items[0].quad);
    try std.testing.expect(bounds.x0 <= 35.01 and bounds.x1 >= 769.99);
}

test "a tilted row joins across three tiles without picking up a parallel row or crossing column" {
    const gpa = std.testing.allocator;
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    var storage = [_]Box{
        testBox(0, 0, 0), testBox(1, 70, 0), testBox(1, 0, 25), testBox(2, 140, 0), testBox(2, 0, 0),
    };
    // Rotate the final box about the centre of the first.
    storage[4].quad = geometry.transformQuad(geometry.Matrix.affine(0, -1, 60, 1, 0, -40), storage[4].quad);
    const tilt = geometry.Matrix.affine(0.8, -0.6, 100, 0.6, 0.8, 100);
    for (&storage) |*box| box.quad = geometry.transformQuad(tilt, box.quad);
    var boxes = std.ArrayList(Box).initBuffer(&storage);
    boxes.items.len = storage.len;
    try mergeAcrossTiles(gpa, &ws, &boxes);
    try std.testing.expectEqual(3, boxes.items.len);
    const row = geometry.quadSize(boxes.items[0].quad);
    try std.testing.expectApproxEqAbs(@as(f32, 240), row.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 20), row.height, 0.01);
}

test "overlap of expanded column edges cannot join separate cells" {
    const gpa = std.testing.allocator;
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    // The right column appears in one or both tiles.
    for ([_]usize{ 3, 4 }) |count| {
        var storage = [_]Box{ testBox(0, 0, 0), testBox(0, 98, 0), testBox(1, 0, 0), testBox(1, 98, 0) };
        var boxes = std.ArrayList(Box).initBuffer(&storage);
        boxes.items.len = count;
        try mergeAcrossTiles(gpa, &ws, &boxes);
        try std.testing.expectEqual(2, boxes.items.len);
        for (boxes.items) |box| try std.testing.expectEqual(100, geometry.quadSize(box.quad).width);
    }
}

test "a tall glyph in the overlap belongs to its row, a glyph beyond the row survives" {
    const gpa = std.testing.allocator;
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    // A tile can see only the last glyph, as in line-ar.png.
    const row = testBox(0, 0, 0);
    var glyph = testBox(1, 0, 0);
    glyph.quad = geometry.transformQuad(geometry.Matrix.scaleTranslate(0.1, 0.9, 80, 1), glyph.quad);
    var outside = glyph;
    outside.quad = geometry.transformQuad(geometry.Matrix.scaleTranslate(1, 1, 25, 0), glyph.quad);
    var storage = [_]Box{ row, glyph, outside };
    var boxes = std.ArrayList(Box).initBuffer(&storage);
    boxes.items.len = storage.len;
    try mergeAcrossTiles(gpa, &ws, &boxes);
    try std.testing.expectEqualSlices(Box, &.{ row, outside }, boxes.items);
}

test "page tiling covers the scaled view" {
    const t = tileForPage(1080, 2400, 640, 640);
    try std.testing.expectEqual(@as(f32, 1), t.scale);
    try std.testing.expectEqual(@as(u32, 2), t.columns);
    try std.testing.expect((t.rows - 1) * t.step_y + 640 >= 2400);
    const last = t.tileToView(t.count() - 1).apply(640, 640);
    try std.testing.expect(last.x >= 1080 and last.y >= 2400);
    const small = tileForPage(300, 100, 640, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 7.36), small.scale, 1e-4);
}

test "findBoxes finds a filled rectangle" {
    const gpa = std.testing.allocator;
    const w = 64;
    const h = 32;
    var prob: [w * h]f32 = @splat(0);
    for (10..20) |y| for (8..50) |x| {
        prob[y * w + x] = 0.9;
    };
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    var boxes: std.ArrayList(Box) = .empty;
    defer boxes.deinit(gpa);
    const truncated = try findBoxes(gpa, &ws, &prob, w, h, .{ .thresh = 0.3, .box_thresh = 0.6, .unclip_ratio = 1.5, .max_candidates = 10 }, &boxes);
    try std.testing.expect(!truncated);
    try std.testing.expectEqual(@as(usize, 1), boxes.items.len);
    const b = boxes.items[0];
    try std.testing.expect(b.score > 0.85);
    // The 41 by 9 rectangle grows by 41 * 9 * 1.5 / (2 * 50) pixels on each side.
    const s = geometry.quadSize(b.quad);
    try std.testing.expectApproxEqAbs(@as(f32, 41 + 11.07), s.width, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 9 + 11.07), s.height, 0.1);
    try std.testing.expect(b.quad[0].x < b.quad[1].x and b.quad[0].y < b.quad[3].y);
}

test "findBoxes drops thin and faint regions" {
    const gpa = std.testing.allocator;
    const w = 32;
    var prob: [w * w]f32 = @splat(0);
    for (2..30) |x| prob[5 * w + x] = 0.9; // one pixel tall
    for (10..20) |y| for (5..25) |x| {
        prob[y * w + x] = 0.35; // above thresh, below box_thresh
    };
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    var boxes: std.ArrayList(Box) = .empty;
    defer boxes.deinit(gpa);
    _ = try findBoxes(gpa, &ws, &prob, w, w, .{ .thresh = 0.3, .box_thresh = 0.6, .unclip_ratio = 1.5, .max_candidates = 10 }, &boxes);
    try std.testing.expectEqual(@as(usize, 0), boxes.items.len);
}

test "component limit keeps the first boxes and does not materialize discarded points" {
    const gpa = std.testing.allocator;
    var ws: Workspace = .{};
    defer ws.deinit(gpa);
    var boxes: std.ArrayList(Box) = .empty;
    defer boxes.deinit(gpa);
    var prob: [48 * 16]f32 = @splat(0);
    for (2..12) |y| {
        for (0..3) |c| @memset(prob[y * 48 + c * 16 + 2 ..][0..10], 0.9);
    }
    for ([_]u32{ 0, 2, 3 }) |limit| {
        boxes.clearRetainingCapacity();
        const partial = try findBoxes(gpa, &ws, &prob, 48, 16, .{ .thresh = 0.3, .box_thresh = 0.6, .unclip_ratio = 1.5, .max_candidates = limit }, &boxes);
        try std.testing.expectEqual(limit < 3, partial);
        try std.testing.expectEqual(limit, boxes.items.len);
        try std.testing.expectEqual(limit * 20, ws.points.items.len);
        for (boxes.items, 0..) |box, i| try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(16 * i)) - 1.375, box.quad[0].x, 0.01);
    }
}
