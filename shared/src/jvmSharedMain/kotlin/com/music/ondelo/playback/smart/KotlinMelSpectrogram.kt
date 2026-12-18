/*
 * Ported from Orchard (https://github.com/SFG5453/Orchard).
 *
 * Copyright (C) 2026 SFG545 (original Orchard implementation)
 * Copyright (C) 2026 Kushagra Singh (BitChord adaptation)
 *
 * Orchard's original source is licensed under the GNU Affero General Public
 * License, version 3 or later. Per AGPLv3 section 13, this file is combined
 * here into BitChord -- a work licensed under the GNU General Public
 * License, version 3 or later -- and remains itself governed by the AGPLv3
 * as part of that combination.
 *
 * This program is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero
 * General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

package com.music.ondelo.playback.smart

import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.ln1p
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * `native/analyzer/mel_spectrogram.cpp` line for line, for computers the native library isn't built for. The constants
 * belong to the trained model, so any change there has to be made here too.
 */
internal object KotlinMelSpectrogram {
    private const val RATE = 22_050.0
    private const val FFT = 1024
    private const val HOP = 441
    private const val MELS = 128
    private const val BINS = FFT / 2 + 1

    private class Filter(val first: Int, val weights: DoubleArray)

    private val window = DoubleArray(FFT) { 0.5 - 0.5 * cos(2 * PI * it / FFT) }
    private val filters: List<Filter> by lazy(::melFilters)

    /** Row-major frames of 128 bands; empty when the audio is too short. */
    fun compute(samples: FloatArray): FloatArray {
        val pad = FFT / 2
        if (samples.size <= pad + 1) return FloatArray(0)
        // Mirrored at both ends, so frame f is centred on sample f * hop.
        fun at(index: Int): Float = when {
            index < 0 -> samples[-index]
            index >= samples.size -> samples[2 * samples.size - 2 - index]
            else -> samples[index]
        }
        val frames = samples.size / HOP + 1
        val values = FloatArray(frames * MELS)
        val real = DoubleArray(FFT)
        val imaginary = DoubleArray(FFT)
        val magnitude = DoubleArray(BINS)
        val scale = sqrt(FFT.toDouble())
        for (frame in 0 until frames) {
            val start = frame * HOP - pad
            for (i in 0 until FFT) {
                real[i] = at(start + i) * window[i]
                imaginary[i] = 0.0
            }
            fft(real, imaginary)
            for (bin in 0 until BINS) magnitude[bin] = hypot(real[bin], imaginary[bin]) / scale
            for (mel in 0 until MELS) {
                val filter = filters[mel]
                var energy = 0.0
                for (i in filter.weights.indices) energy += magnitude[filter.first + i] * filter.weights[i]
                values[frame * MELS + mel] = ln1p(1000.0 * max(energy, 1e-10)).toFloat()
            }
        }
        return values
    }

    private val turnReal = DoubleArray(FFT / 2) { cos(-2 * PI * it / FFT) }
    private val turnImaginary = DoubleArray(FFT / 2) { sin(-2 * PI * it / FFT) }

    private fun fft(real: DoubleArray, imaginary: DoubleArray) {
        var swapped = 0
        for (index in 1 until FFT) {
            var bit = FFT shr 1
            while (swapped and bit != 0) {
                swapped = swapped xor bit
                bit = bit shr 1
            }
            swapped = swapped xor bit
            if (index < swapped) {
                real[index] = real[swapped].also { real[swapped] = real[index] }
                imaginary[index] = imaginary[swapped].also { imaginary[swapped] = imaginary[index] }
            }
        }
        var length = 2
        while (length <= FFT) {
            val half = length / 2
            val step = FFT / length
            for (start in 0 until FFT step length) {
                for (offset in 0 until half) {
                    val even = start + offset
                    val odd = even + half
                    val wr = turnReal[offset * step]
                    val wi = turnImaginary[offset * step]
                    val r = real[odd] * wr - imaginary[odd] * wi
                    val i = real[odd] * wi + imaginary[odd] * wr
                    real[odd] = real[even] - r
                    imaginary[odd] = imaginary[even] - i
                    real[even] += r
                    imaginary[even] += i
                }
            }
            length *= 2
        }
    }

    private const val LINEAR_STEP = 200.0 / 3
    private const val LOG_FROM_MEL = 1000.0 / LINEAR_STEP
    private val logStep = ln(6.4) / 27

    private fun hzToMel(hz: Double) = if (hz >= 1000) LOG_FROM_MEL + ln(hz / 1000) / logStep else hz / LINEAR_STEP
    private fun melToHz(mel: Double) = if (mel >= LOG_FROM_MEL) 1000 * exp(logStep * (mel - LOG_FROM_MEL)) else LINEAR_STEP * mel

    private fun melFilters(): List<Filter> {
        val low = hzToMel(30.0)
        val high = hzToMel(11_000.0)
        val edges = DoubleArray(MELS + 2) { melToHz(low + (high - low) * it / (MELS + 1)) }
        return List(MELS) { mel ->
            val (left, centre, right) = Triple(edges[mel], edges[mel + 1], edges[mel + 2])
            val first = max(0, floor(left * FFT / RATE).toInt())
            val last = min(BINS - 1, ceil(right * FFT / RATE).toInt())
            Filter(first, DoubleArray(last - first + 1) {
                val hz = (first + it) * RATE / FFT
                max(0.0, min((hz - left) / (centre - left), (right - hz) / (right - centre)))
            })
        }
    }
}
