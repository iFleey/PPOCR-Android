# Image recognition intents

To open the viewer, use `ACTION_SEND` with the image’s MIME type and a `content://` URI in
`EXTRA_STREAM`. Grant temporary read access. PPOCR leaves the gallery unchanged.

## Get text back

Launch this intent from the foreground with `ActivityResultContracts.StartActivityForResult`.
Pass the `content://` URI as data so Android can grant read access.

```kotlin
val request = Intent("me.fleey.ppocr.action.RECOGNIZE")
  .setPackage("me.fleey.ppocr")
  .setDataAndType(uri, mimeType)
  .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
```

PPOCR uses the selected recognition language and closes when recognition finishes.

| Result code | Meaning |
| --- | --- |
| `RESULT_OK` | `Intent.EXTRA_TEXT` contains the text or an empty string if no text was found. |
| `RESULT_CANCELED` | The user canceled. |
| `RESULT_FIRST_USER` | PPOCR couldn’t read the image, load the model or recognize the text. |

The `text/plain` result preserves reading order and separates lines with `\n`. It includes lines below
the viewer’s confidence threshold. The boolean extra `me.fleey.ppocr.extra.PARTIAL` is true if the
detector reached its candidate limit.
