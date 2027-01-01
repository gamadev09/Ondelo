package com.music.ondelo.playback

import com.music.ondelo.data.model.Song
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class RecommendationEngineTest {

    private fun song(
        id: String,
        title: String = "Track $id",
        artist: String = "Artist $id",
        duration: String = "3:20",
        isVideo: Boolean = false,
    ) = Song(
        videoId = id,
        title = title,
        artist = artist,
        thumbnailUrl = null,
        durationText = duration,
        isVideo = isVideo,
    )

    @Test
    fun filtersSpamVariantsUnlessSeedHasMarker() {
        val seed = song("seed", title = "Blinding Lights", artist = "The Weeknd")
        val candidates = listOf(
            song("a", title = "Blinding Lights (Slowed + Reverb)", artist = "Random Remix"),
            song("b", title = "Save Your Tears (Nightcore)", artist = "NightcoreLab"),
            song("c", title = "Starboy (Karaoke Version)", artist = "SingKing"),
            song("d", title = "After Hours", artist = "The Weeknd"),
            song("e", title = "Levitating", artist = "Dua Lipa"),
        )

        val normalResult = RecommendationEngine.rankAndSequence(
            seed = seed,
            existing = listOf(seed),
            primaryCandidates = candidates,
            limit = 10,
            random = Random(42),
        )
        val ids = normalResult.map { it.videoId }
        assertFalse("a" in ids)
        assertFalse("b" in ids)
        assertFalse("c" in ids)
        assertTrue("d" in ids)
        assertTrue("e" in ids)

        val slowedSeed = song("slowSeed", title = "Midnight City (Slowed + Reverb)", artist = "M83")
        val slowedResult = RecommendationEngine.rankAndSequence(
            seed = slowedSeed,
            existing = listOf(slowedSeed),
            primaryCandidates = listOf(song("a", title = "Outro (Slowed + Reverb)", artist = "M83")),
            limit = 5,
            random = Random(42),
        )
        assertEquals(listOf("a"), slowedResult.map { it.videoId })
    }

    @Test
    fun deduplicatesSameRecordingAcrossIdsAndPools() {
        val seed = song("seed", title = "Tití Me Preguntó", artist = "Bad Bunny")
        val primary = listOf(
            song("v1", title = "Tití Me Preguntó (Official Video)", artist = "Bad Bunny"),
            song("v2", title = "Moscow Mule", artist = "Bad Bunny"),
            song("v3", title = "Provenza", artist = "Karol G"),
        )
        val secondary = listOf(
            song("v3_alt", title = "Provenza (Official Audio)", artist = "Karol G"),
            song("v4", title = "Pepas", artist = "Farruko"),
        )

        val result = RecommendationEngine.rankAndSequence(
            seed = seed,
            existing = listOf(seed),
            primaryCandidates = primary,
            secondaryCandidates = secondary,
            limit = 10,
            random = Random(7),
        )
        val titles = result.map { QueueBuilder.normalisedTitle(it.title) }
        assertFalse("titi me pregunto" in titles)
        assertEquals(titles.size, titles.distinct().size)
        assertEquals(3, result.size)
    }

    @Test
    fun enforcesArtistSpacingAndArtistCaps() {
        val seed = song("seed", title = "Seed Track", artist = "Artist A")
        val candidates = listOf(
            song("a1", title = "A1", artist = "Artist A"),
            song("a2", title = "A2", artist = "Artist A"),
            song("a3", title = "A3", artist = "Artist A"),
            song("a4", title = "A4", artist = "Artist A"),
            song("b1", title = "B1", artist = "Artist B"),
            song("b2", title = "B2", artist = "Artist B"),
            song("b3", title = "B3", artist = "Artist B"),
            song("c1", title = "C1", artist = "Artist C"),
            song("d1", title = "D1", artist = "Artist D"),
        )

        val result = RecommendationEngine.rankAndSequence(
            seed = seed,
            existing = listOf(seed),
            primaryCandidates = candidates,
            limit = 10,
            random = Random(1),
        )

        // Caps enforced
        assertTrue(result.count { it.artist == "Artist A" } <= RecommendationEngine.SEED_ARTIST_LIMIT)
        assertTrue(result.count { it.artist == "Artist B" } <= RecommendationEngine.PER_ARTIST_LIMIT)

        // No back-to-back same artist when alternatives exist
        val firstArtists = result.take(5).map { it.artist }
        for (i in 1 until firstArtists.size) {
            assertFalse(firstArtists[i] == firstArtists[i - 1], "Back-to-back artist in $firstArtists")
        }
    }

    @Test
    fun sessionSkipPenaltyAndBoostSteerRecommendations() {
        val seed = song("seed", title = "Seed", artist = "SeedArtist")
        val skipped = song("skip1", title = "Skipped Track", artist = "SkippedArtist")
        val boosted = song("boost1", title = "Loved Track", artist = "BoostedArtist")
        val neutral = song("neut1", title = "Neutral Track", artist = "NeutralArtist")

        val profile = ListenerProfile(
            sessionSkippedVideoIds = setOf("skip1"),
            sessionSkippedArtists = setOf("skippedartist"),
            sessionBoostedArtists = setOf("boostedartist"),
        )

        val result = RecommendationEngine.rankAndSequence(
            seed = seed,
            existing = listOf(seed),
            primaryCandidates = listOf(skipped, neutral, boosted),
            profile = profile,
            limit = 3,
            random = Random(3),
        )

        assertEquals("boost1", result.first().videoId)
        assertEquals("skip1", result.last().videoId)
    }

    @Test
    fun recencyDecayDemotesRecentlyPlayedTracks() {
        val now = 1_700_000_000_000L
        val seed = song("seed", title = "Seed", artist = "SeedArtist")
        val justPlayed = song("recent", title = "Just Played", artist = "Artist R")
        val fresh = song("fresh", title = "Fresh Track", artist = "Artist F")

        val profile = ListenerProfile(
            recentHistory = listOf(PlayRecord(justPlayed, now - 30L * 60L * 1000L)),
            nowMs = now,
        )

        val result = RecommendationEngine.rankAndSequence(
            seed = seed,
            existing = listOf(seed),
            primaryCandidates = listOf(justPlayed, fresh),
            profile = profile,
            limit = 2,
            random = Random(5),
        )

        assertEquals("fresh", result.first().videoId)
    }

    @Test
    fun crossSeedAgreementBoostsSharedCandidates() {
        val seed = song("seed", title = "Seed", artist = "SeedArtist")
        val shared = song("shared", title = "Bridge Hit", artist = "Artist Shared")
        val onlyPrimary = song("pOnly", title = "Primary Only", artist = "Artist P")
        val onlySecondary = song("sOnly", title = "Secondary Only", artist = "Artist S")

        val result = RecommendationEngine.rankAndSequence(
            seed = seed,
            existing = listOf(seed),
            primaryCandidates = listOf(onlyPrimary, shared),
            secondaryCandidates = listOf(onlySecondary, shared),
            limit = 3,
            random = Random(9),
        )

        assertEquals("shared", result.first().videoId)
    }
}
