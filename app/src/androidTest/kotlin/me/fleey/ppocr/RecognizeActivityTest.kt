/*
 * Copyright (C) 2026 Fleey
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package me.fleey.ppocr

import android.app.Activity
import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.provider.MediaStore
import androidx.core.net.toUri
import androidx.lifecycle.ViewModelProvider
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RecognizeActivityTest {
  private val instrumentation = InstrumentationRegistry.getInstrumentation()
  private val context = instrumentation.targetContext

  @Test
  fun acceptsOneSharedImageAndIgnoresTheCaption() {
    val image = "content://images/one".toUri()
    val clip = ClipData.newRawUri(null, image)
    val share = Intent(Intent.ACTION_SEND).setType("image/png")
      .putExtra(Intent.EXTRA_TEXT, "https://example.org")
      .apply { clipData = clip }
    assertEquals(image, share.imageUri())
    clip.addItem(ClipData.Item("content://images/two".toUri()))
    assertNull(share.imageUri())
    share.putExtra(Intent.EXTRA_STREAM, "file:///private/image.png".toUri())
    assertNull(share.imageUri())
  }

  @Test
  fun sharingDoesNotImportTheImageOrReturnTextToTheSender() = withImage { uri ->
    val gallery = context.filesDir.resolve("gallery")
    val before = gallery.list().orEmpty().toSet()
    val share = Intent(Intent.ACTION_SEND).setPackage(context.packageName).setType("image/png")
      .putExtra(Intent.EXTRA_STREAM, uri)
      .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    ActivityScenario.launchActivityForResult<RecognizeActivity>(share).use { scenario ->
      lateinit var model: RecognizeViewModel
      scenario.onActivity { model = ViewModelProvider(it)[RecognizeViewModel::class.java] }
      val page = runBlocking {
        withTimeout(30_000) { model.page.first { it.result != null || it.error != null } }
      }
      assertTrue("The quick brown fox jumps over 13 lazy dogs." in checkNotNull(page.result).text)
      scenario.recreate()
      scenario.onActivity {
        assertSame(page.result, ViewModelProvider(it)[RecognizeViewModel::class.java].page.value.result)
        it.finish()
      }
      val result = scenario.result
      assertEquals(Activity.RESULT_CANCELED, result.resultCode)
      assertNull(result.resultData)
      assertEquals(before, gallery.list().orEmpty().toSet())
    }
  }

  private fun withImage(test: (Uri) -> Unit) {
    val resolver = context.contentResolver
    val values = ContentValues().apply {
      put(MediaStore.Images.Media.MIME_TYPE, "image/png")
      put(MediaStore.Images.Media.IS_PENDING, 1)
    }
    val uri = checkNotNull(resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values))
    try {
      instrumentation.context.assets.open("page.png").use { input ->
        checkNotNull(resolver.openOutputStream(uri)).use { input.copyTo(it) }
      }
      test(uri)
    } finally {
      resolver.delete(uri, null, null)
    }
  }
}
