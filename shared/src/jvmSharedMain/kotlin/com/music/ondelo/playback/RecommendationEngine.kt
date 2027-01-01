package com.music.ondelo.playback

import com.music.ondelo.data.YtMusicRepository
import com.music.ondelo.data.model.Song
import java.util.Locale
import kotlin.math.ln
import kotlin.random.Random

/** A single historical play event used to model recency and artist affinity. */
data class PlayRecord(
    val song: Song,
    val playedAtMs: Long,
)

/**
 * Local-first listener signals used to personalize radio and autoplay queues
 * without requiring any external recommendation service.
 */
data class ListenerProfile(
    val likedSongs: List<Song> = emptyList(),
    val recentHistory: List<PlayRecord> = emptyList(),
    val sessionSkippedVideoIds: Set<String> = emptySet(),
    val sessionSkippedArtists: Set<String> = emptySet(),
    val sessionBoostedArtists: Set<String> = emptySet(),
    val nowMs: Long = System.currentTimeMillis(),
) {
    companion object {
        val Empty = ListenerProfile()
    }
}

/**
 * Spotify-inspired recommendation ranker and sequencer built on top of YouTube
 * Music's collaborative watch queues.
 *
 * Compared to raw YouTube `radio(seed)` lists, this engine:
 *  - Expands candidates via a 2-hop collaborative bridge track (primary seed +
 *    secondary related-artist radio) and rewards cross-seed agreement.
 *  - Filters out YouTube variant spam (`slowed`, `sped up`, `nightcore`,
 *    `karaoke`, `8d`, `1 hour`, `bass boosted`, etc.) unless the seed itself
 *    carries that marker.
 *  - Scores candidates with personal artist affinity, liked-track familiarity,
 *    freshness/recency decay, session skip/completion feedback, and duration
 *    sanity.
 *  - Sequences results greedily with artist spacing (no back-to-back same
 *    artist), per-artist caps, and familiar/discovery interleaving.
 */
object RecommendationEngine {

    const val PER_ARTIST_LIMIT = 2
    const val SEED_ARTIST_LIMIT = 3
    const val ARTIST_SPACING_WINDOW = 3

    private const val TWO_HOURS_MS = 2L * 60L * 60L * 1000L
    private const val ONE_DAY_MS = 24L * 60L * 60L * 1000L
    private const val THREE_DAYS_MS = 3L * ONE_DAY_MS

    private val VARIANT_MARKERS: List<Pair<String, Regex>> = listOf(
        "slowed" to Regex("""\bslowed\b""", RegexOption.IGNORE_CASE),
        "sped up" to Regex("""\b(?:sped\s*up|speed\s*up)\b""", RegexOption.IGNORE_CASE),
        "nightcore" to Regex("""\bnightcore\b""", RegexOption.IGNORE_CASE),
        "8d" to Regex("""\b8d\b""", RegexOption.IGNORE_CASE),
        "karaoke" to Regex("""\bkaraoke\b""", RegexOption.IGNORE_CASE),
        "instrumental" to Regex("""\binstrumental\b""", RegexOption.IGNORE_CASE),
        "bass boosted" to Regex("""\bbass\s*boosted\b""", RegexOption.IGNORE_CASE),
        "1 hour" to Regex("""\b(?:1|2|3|10)\s*(?:hr|hrs|hour|hours)\b""", RegexOption.IGNORE_CASE),
        "loop" to Regex("""\b(?:loop|looped|extended\s+loop)\b""", RegexOption.IGNORE_CASE),
        "reverb" to Regex("""\b(?:reverb|reverbed)\b""", RegexOption.IGNORE_CASE),
    )

    private data class CandidateEntry(
        val song: Song,
        val artists: Set<String>,
        var primaryRank: Int? = null,
        var secondaryRank: Int? = null,
    )

    private data class ScoredCandidate(
        val song: Song,
        val artists: Set<String>,
        val baseScore: Double,
        val isFamiliar: Boolean,
    )

    /**
     * Fetches a 2-hop collaborative candidate pool (primary seed radio + a
     * secondary bridge track radio) and ranks/sequences up to [limit] tracks.
     */
    suspend fun recommendNext(
        seed: Song,
        existing: List<Song>,
        profile: ListenerProfile = ListenerProfile.Empty,
        limit: Int = 25,
        preferVideos: Boolean = false,
    ): Result<List<Song>> {
        val primary = YtMusicRepository.radio(seed.videoId, preferVideo = preferVideos)
            .getOrElse { return Result.failure(it) }

        val seedArtists = QueueBuilder.artistSet(seed.artist)
        val bridge = primary.firstOrNull { candidate ->
            if (candidate.videoId == seed.videoId) return@firstOrNull false
            if (!preferVideos && candidate.isVideo) return@firstOrNull false
            if (candidate.videoId in profile.sessionSkippedVideoIds) return@firstOrNull false
            if (existing.any { QueueBuilder.isSameRecording(it, candidate) }) return@firstOrNull false
            val artists = QueueBuilder.artistSet(candidate.artist)
            artists.isNotEmpty() && artists.none { it in seedArtists } && artists.none { it in profile.sessionSkippedArtists }
        }

        val secondary = if (bridge != null) {
            YtMusicRepository.radio(bridge.videoId, preferVideo = preferVideos).getOrNull().orEmpty()
        } else {
            emptyList()
        }

        return Result.success(
            rankAndSequence(
                seed = seed,
                existing = existing,
                primaryCandidates = primary,
                secondaryCandidates = secondary,
                profile = profile,
                limit = limit,
                preferVideos = preferVideos,
            ),
        )
    }

    /**
     * Pure scoring and sequencing over [primaryCandidates] and [secondaryCandidates].
     * Deterministic when passed a seeded [random].
     */
    fun rankAndSequence(
        seed: Song,
        existing: List<Song>,
        primaryCandidates: List<Song>,
        secondaryCandidates: List<Song> = emptyList(),
        profile: ListenerProfile = ListenerProfile.Empty,
        limit: Int = 25,
        preferVideos: Boolean = false,
        random: Random = Random.Default,
    ): List<Song> {
        if (limit <= 0) return emptyList()

        val filteredPrimary = filterMediaKind(primaryCandidates, preferVideos)
        val filteredSecondary = filterMediaKind(secondaryCandidates, preferVideos)
        val seedMarkers = variantMarkersIn(seed.title)
        val seedDurationSec = parseDurationSeconds(seed.durationText)
        val seedArtists = QueueBuilder.artistSet(seed.artist)

        val blocked = buildList {
            addAll(existing)
            if (existing.none { QueueBuilder.isSameRecording(it, seed) }) add(seed)
        }

        // Merge primary and secondary pools, deduplicating recordings while preserving both ranks.
        val merged = mutableListOf<CandidateEntry>()

        fun ingest(list: List<Song>, isPrimary: Boolean) {
            list.forEachIndexed { idx, song ->
                if (blocked.any { QueueBuilder.isSameRecording(it, song) }) return@forEachIndexed
                if (isUnwantedVariant(song.title, seedMarkers)) return@forEachIndexed

                val match = merged.firstOrNull { QueueBuilder.isSameRecording(it.song, song) }
                if (match != null) {
                    if (isPrimary) {
                        if (match.primaryRank == null) match.primaryRank = idx
                    } else {
                        if (match.secondaryRank == null) match.secondaryRank = idx
                    }
                } else {
                    merged += CandidateEntry(
                        song = song,
                        artists = QueueBuilder.artistSet(song.artist),
                        primaryRank = if (isPrimary) idx else null,
                        secondaryRank = if (isPrimary) null else idx,
                    )
                }
            }
        }

        ingest(filteredPrimary, isPrimary = true)
        ingest(filteredSecondary, isPrimary = false)
        if (merged.isEmpty()) return emptyList()

        // Precompute personal taste lookups.
        val likedVideoIds = profile.likedSongs.mapTo(HashSet()) { it.videoId }
        val artistCounts = HashMap<String, Int>()
        for (liked in profile.likedSongs) {
            for (a in QueueBuilder.artistSet(liked.artist)) {
                artistCounts[a] = (artistCounts[a] ?: 0) + 3
            }
        }
        val lastPlayedByVideo = HashMap<String, Long>()
        val playedRecordings = mutableListOf<Song>()
        for (record in profile.recentHistory) {
            val prev = lastPlayedByVideo[record.song.videoId]
            if (prev == null || record.playedAtMs > prev) {
                lastPlayedByVideo[record.song.videoId] = record.playedAtMs
            }
            playedRecordings += record.song
            for (a in QueueBuilder.artistSet(record.song.artist)) {
                artistCounts[a] = (artistCounts[a] ?: 0) + 1
            }
        }

        val maxPrimary = maxOf(filteredPrimary.size - 1, 15).toDouble()
        val maxSecondary = maxOf(filteredSecondary.size - 1, 15).toDouble()

        val scored = merged.map { entry ->
            var score = 0.0

            val pRank = entry.primaryRank
            val sRank = entry.secondaryRank
            if (pRank != null) {
                score += 1.0 - 0.65 * (pRank / maxPrimary)
            }
            if (sRank != null) {
                val sScore = 0.65 - 0.40 * (sRank / maxSecondary)
                score = if (pRank != null) score + 0.25 + sScore * 0.25 else sScore
            }

            // Personal artist affinity (log-scaled so one artist never dominates).
            val bestAffinityCount = entry.artists.maxOfOrNull { artistCounts[it] ?: 0 } ?: 0
            if (bestAffinityCount > 0) {
                score += (ln(1.0 + bestAffinityCount.toDouble()) * 0.11).coerceAtMost(0.30)
            }

            val isLiked = entry.song.videoId in likedVideoIds ||
                profile.likedSongs.any { QueueBuilder.isSameRecording(it, entry.song) }
            if (isLiked) score += 0.12

            val lastPlayedMs = lastPlayedByVideo[entry.song.videoId]
            val wasPlayedBefore = lastPlayedMs != null ||
                playedRecordings.any { QueueBuilder.isSameRecording(it, entry.song) }

            if (lastPlayedMs != null) {
                val ageMs = (profile.nowMs - lastPlayedMs).coerceAtLeast(0L)
                when {
                    ageMs < TWO_HOURS_MS -> score -= 0.55
                    ageMs < ONE_DAY_MS -> score -= 0.30
                    ageMs < THREE_DAYS_MS -> score -= 0.12
                }
            } else if (!wasPlayedBefore) {
                // Discovery bonus for tracks the listener has never heard.
                score += 0.14
            }

            // Session feedback (negative skip signal & positive engagement signal).
            if (entry.song.videoId in profile.sessionSkippedVideoIds) {
                score -= 1.20
            }
            if (entry.artists.any { it in profile.sessionSkippedArtists }) {
                score -= 0.45
            }
            if (entry.artists.any { it in profile.sessionBoostedArtists }) {
                score += 0.22
            }

            // Duration sanity: demote ultra-short skits or long DJ mixes unless the seed matches.
            val durSec = parseDurationSeconds(entry.song.durationText)
            if (durSec != null) {
                if (durSec < 60 && (seedDurationSec == null || seedDurationSec >= 60)) {
                    score -= 0.35
                } else if (durSec > 600 && (seedDurationSec == null || seedDurationSec <= 600)) {
                    score -= 0.35
                }
            }

            // Subtle stochastic jitter so re-seeding the same track stays fresh.
            score += (random.nextDouble() - 0.5) * 0.16

            ScoredCandidate(
                song = entry.song,
                artists = entry.artists,
                baseScore = score,
                isFamiliar = isLiked || wasPlayedBefore,
            )
        }.toMutableList()

        // Greedy sequencer enforcing artist caps, artist spacing, and familiar/discovery balance.
        val out = mutableListOf<Song>()
        val perArtist = HashMap<String, Int>()
        val recentArtists = ArrayDeque<Set<String>>()
        if (seedArtists.isNotEmpty()) recentArtists.addLast(seedArtists)
        val recentFamiliar = ArrayDeque<Boolean>()

        while (out.size < limit && scored.isNotEmpty()) {
            var bestIdx = -1
            var bestScore = Double.NEGATIVE_INFINITY

            for (i in scored.indices) {
                val cand = scored[i]
                val primaryKey = cand.artists.minOrNull()
                if (primaryKey != null) {
                    val cap = if (cand.artists.any { it in seedArtists }) SEED_ARTIST_LIMIT else PER_ARTIST_LIMIT
                    if ((perArtist[primaryKey] ?: 0) >= cap) continue
                }

                var adjusted = cand.baseScore

                // Strong artist spacing penalty across the last ARTIST_SPACING_WINDOW slots.
                if (cand.artists.isNotEmpty() && recentArtists.isNotEmpty()) {
                    val historyList = recentArtists.toList()
                    for (offset in 1..historyList.size) {
                        val prevArtists = historyList[historyList.size - offset]
                        if (cand.artists.any { it in prevArtists }) {
                            adjusted -= when (offset) {
                                1 -> 0.85
                                2 -> 0.45
                                else -> 0.20
                            }
                            break
                        }
                    }
                }

                // Softly interleave familiar and discovery tracks (avoid 4+ of the same in a row).
                if (recentFamiliar.size >= 3 && recentFamiliar.all { it == cand.isFamiliar }) {
                    adjusted -= 0.12
                }

                if (adjusted > bestScore) {
                    bestScore = adjusted
                    bestIdx = i
                }
            }

            if (bestIdx < 0) break
            val picked = scored.removeAt(bestIdx)
            out += picked.song

            picked.artists.minOrNull()?.let { key ->
                perArtist[key] = (perArtist[key] ?: 0) + 1
            }
            recentArtists.addLast(picked.artists)
            while (recentArtists.size > ARTIST_SPACING_WINDOW) recentArtists.removeFirst()

            recentFamiliar.addLast(picked.isFamiliar)
            while (recentFamiliar.size > 3) recentFamiliar.removeFirst()
        }

        return out
    }

    private fun filterMediaKind(candidates: List<Song>, preferVideos: Boolean): List<Song> {
        val songsOnly = candidates.filterNot { it.isVideo }
        val videosOnly = candidates.filter { it.isVideo }
        return when {
            preferVideos && videosOnly.size >= QueueBuilder.MIN_VIDEO_STATION -> videosOnly
            preferVideos -> candidates
            else -> songsOnly.ifEmpty { candidates }
        }
    }

    private fun variantMarkersIn(title: String): Set<String> {
        val lower = title.lowercase(Locale.ROOT)
        return VARIANT_MARKERS.mapNotNull { (key, regex) ->
            if (regex.containsMatchIn(lower)) key else null
        }.toSet()
    }

    private fun isUnwantedVariant(title: String, allowedMarkers: Set<String>): Boolean {
        val markers = variantMarkersIn(title)
        return markers.any { it !in allowedMarkers }
    }

    internal fun parseDurationSeconds(durationText: String?): Int? {
        if (durationText.isNullOrBlank()) return null
        val parts = durationText.trim().split(":").mapNotNull { it.toIntOrNull() }
        return when (parts.size) {
            2 -> parts[0] * 60 + parts[1]
            3 -> parts[0] * 3600 + parts[1] * 60 + parts[2]
            else -> null
        }
    }
}
