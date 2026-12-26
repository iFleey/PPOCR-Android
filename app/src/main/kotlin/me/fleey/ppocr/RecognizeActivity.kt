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
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.res.stringResource
import androidx.core.content.IntentCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import me.fleey.ppocr.ui.AppTheme
import me.fleey.ppocr.ui.appViewModel
import me.fleey.ppocr.ui.common.EmptyState
import me.fleey.ppocr.ui.icon.AppIcons
import me.fleey.ppocr.ui.viewer.ImageViewer
import me.fleey.ppocr.ui.viewer.PageReader
import me.fleey.ppocr.ui.viewer.PageState

class RecognizeActivity : ComponentActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    enableEdgeToEdge()
    setRecentsScreenshotEnabled(false)
    val uri = intent.imageUri()
    setContent {
      val page = if (uri == null) {
        PageState(error = R.string.share_unreadable)
      } else {
        val model = appViewModel { RecognizeViewModel(it, uri) }
        model.page.collectAsStateWithLifecycle().value
      }
      AppTheme { settings ->
        if (page.error != null && page.image == null) {
          Surface {
            EmptyState(AppIcons.Info, stringResource(page.error)) {
              TextButton(onClick = ::finish) { Text(stringResource(R.string.action_back)) }
            }
          }
        } else {
          ImageViewer(page, settings.overlay, onBack = ::finish)
        }
      }
    }
  }
}

internal fun Intent.imageUri(): Uri? {
  if (action != Intent.ACTION_SEND || type?.startsWith("image/") != true) return null
  val uri = IntentCompat.getParcelableExtra(this, Intent.EXTRA_STREAM, Uri::class.java)
    ?: clipData?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.uri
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
