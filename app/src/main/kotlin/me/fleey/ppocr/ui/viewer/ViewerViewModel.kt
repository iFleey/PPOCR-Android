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

package me.fleey.ppocr.ui.viewer

import android.graphics.ImageDecoder
import androidx.annotation.StringRes
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import me.fleey.ppocr.R
import me.fleey.ppocr.data.EngineRepository
import me.fleey.ppocr.data.EngineState
import me.fleey.ppocr.data.GalleryImage
import me.fleey.ppocr.data.GalleryRepository
import me.fleey.ppocr.ocr.OcrImage
import me.fleey.ppocr.ocr.OcrResult
import me.fleey.ppocr.ui.common.decodeBitmap

internal data class PageState(
  val id: String? = null,
  val image: ImageBitmap? = null,
  val result: OcrResult? = null,
  @StringRes val error: Int? = null,
)

internal class ViewerViewModel(
  private val gallery: GalleryRepository,
  engines: EngineRepository,
) : ViewModel() {
  val images: StateFlow<List<GalleryImage>?> = gallery.images
  private val selected = MutableStateFlow<GalleryImage?>(null)
  private val reader = PageReader(engines)
  val page = reader.page

  init {
    viewModelScope.launch {
      selected.filterNotNull().collectLatest { image ->
        reader.read(ImageDecoder.createSource(image.file), image.id)
      }
    }
  }

  fun show(image: GalleryImage) {
    selected.value = image
  }

  fun delete(image: GalleryImage) {
    viewModelScope.launch { gallery.delete(listOf(image.id)) }
  }
}

internal class PageReader(private val engines: EngineRepository) {
  private val current = MutableStateFlow(PageState())
  val page = current.asStateFlow()

  suspend fun read(
    source: ImageDecoder.Source,
    id: String? = null,
    @StringRes unreadable: Int = R.string.viewer_failed,
  ) {
    current.value = PageState(id)
    val bitmap = try {
      withContext(Dispatchers.IO) { decodeBitmap(source, MAX_SIDE) }
    } catch (e: CancellationException) {
      throw e
    } catch (_: Exception) {
      current.value = PageState(id, error = unreadable)
      return
    }
    val page = PageState(id, bitmap.asImageBitmap())
    engines.state.collectLatest { engine ->
      current.value = when (engine) {
        EngineState.Loading -> page
        EngineState.NoPacks -> page.copy(error = R.string.engine_no_packs)
        is EngineState.Failed -> page.copy(error = R.string.engine_failed)
        is EngineState.Ready -> {
          current.value = page
          try {
            page.copy(result = engines.recognize(OcrImage.Bitmap(bitmap)))
          } catch (e: CancellationException) {
            throw e
          } catch (_: Exception) {
            page.copy(error = R.string.viewer_failed)
          }
        }
      }
    }
  }

  private companion object {
    const val MAX_SIDE = 4000
  }
}
