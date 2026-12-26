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

import android.content.ContentResolver
import android.content.Intent
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.core.content.IntentCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import me.fleey.ppocr.ocr.OcrResult
import me.fleey.ppocr.ui.AppTheme
import me.fleey.ppocr.ui.appViewModel
import me.fleey.ppocr.ui.common.EmptyState
import me.fleey.ppocr.ui.icon.AppIcons
import me.fleey.ppocr.ui.viewer.ImageViewer
import me.fleey.ppocr.ui.viewer.PageReader
import me.fleey.ppocr.ui.viewer.PageState

private const val ACTION_RECOGNIZE = "me.fleey.ppocr.action.RECOGNIZE"
private const val EXTRA_PARTIAL = "me.fleey.ppocr.extra.PARTIAL"

class RecognizeActivity : ComponentActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    enableEdgeToEdge()
    setRecentsScreenshotEnabled(false)
    val returnText = intent.action == ACTION_RECOGNIZE
    val uri = intent.imageUri()
    setContent {
      val page = if (uri == null) {
        PageState(error = R.string.share_unreadable)
      } else {
        val model = appViewModel { RecognizeViewModel(it, uri) }
        model.page.collectAsStateWithLifecycle().value
      }
      if (returnText && (page.result != null || page.error != null)) {
        LaunchedEffect(Unit) { finishRecognition(page.result) }
        return@setContent
      }
      AppTheme { settings ->
        when {
          returnText -> Surface {
            Column(
              Modifier.fillMaxSize().safeDrawingPadding(),
              verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
              horizontalAlignment = Alignment.CenterHorizontally,
            ) {
              CircularProgressIndicator()
              Text(stringResource(R.string.viewer_reading))
              TextButton(onClick = ::finish) { Text(stringResource(R.string.action_cancel)) }
            }
          }

          page.error != null && page.image == null -> Surface {
            EmptyState(AppIcons.Info, stringResource(page.error)) {
              TextButton(onClick = ::finish) { Text(stringResource(R.string.action_back)) }
            }
          }

          else -> ImageViewer(page, settings.overlay, onBack = ::finish)
        }
      }
    }
  }

  private fun finishRecognition(result: OcrResult?) {
    if (result == null) {
      setResult(RESULT_FIRST_USER)
    } else {
      val data = Intent().setType("text/plain")
        .putExtra(Intent.EXTRA_TEXT, result.text)
        .putExtra(EXTRA_PARTIAL, result.partial)
      setResult(RESULT_OK, data)
    }
    finish()
  }
}

internal fun Intent.imageUri(): Uri? {
  if (type?.startsWith("image/") != true) return null
  val uri = when (action) {
    Intent.ACTION_SEND -> IntentCompat.getParcelableExtra(this, Intent.EXTRA_STREAM, Uri::class.java)
      ?: clipData?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.uri

    ACTION_RECOGNIZE -> data?.takeIf { flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0 }
    else -> null
  }
  return uri?.takeIf { it.scheme == ContentResolver.SCHEME_CONTENT }
}

internal class RecognizeViewModel(container: AppContainer, uri: Uri) : ViewModel() {
  val page: StateFlow<PageState>

  init {
    val reader = PageReader(container.engineRepository)
    page = reader.page
    viewModelScope.launch {
      reader.read(ImageDecoder.createSource(container.contentResolver, uri), unreadable = R.string.share_unreadable)
    }
  }
}
