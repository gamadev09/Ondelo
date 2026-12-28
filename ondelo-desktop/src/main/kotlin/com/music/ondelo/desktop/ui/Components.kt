package com.music.ondelo.desktop.ui

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isShiftPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import coil3.compose.AsyncImage
import com.music.ondelo.data.model.ShelfItem
import com.music.ondelo.data.model.Song
import com.music.ondelo.ui.components.ShelfRow
import com.music.ondelo.ui.components.ShelfRowChrome
import com.music.ondelo.ui.components.contextClick
import kotlin.math.abs
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

// region Pictures

private val SizedArtwork = Regex("""=[ws]\d+[^&\s]*""")

/** Google serves a cover at the size its address asks for. */
internal fun artworkUrl(url: String?, pixels: Int): String? =
    url?.takeIf { it.isNotBlank() }?.replace(SizedArtwork, "=w$pixels-h$pixels-l90-rj")

@Composable
internal fun Cover(url: String?, modifier: Modifier = Modifier, pixels: Int = 320, corner: Dp = 8.dp, circle: Boolean = false) {
    Box(
        modifier.clip(if (circle) CircleShape else RoundedCornerShape(corner)).background(ink(0.08f)),
        contentAlignment = Alignment.Center,
    ) {
        if (url.isNullOrBlank()) {
            Icon(Icons.Rounded.MusicNote, contentDescription = null, tint = ink(0.4f), modifier = Modifier.fillMaxSize(0.4f))
        } else {
            AsyncImage(artworkUrl(url, pixels), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        }
    }
}

// endregion

// region Buttons

/** A plain symbol that lights up under the pointer. Its name shows after a moment's rest. */
@Composable
internal fun IconAction(
    icon: ImageVector,
    label: String,
    modifier: Modifier = Modifier,
    size: Dp = 19.dp,
    active: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) 0.88f else 1f)
    Tip(label, modifier) {
        Box(
            modifier = Modifier
                .size(maxOf(size * 1.8f, 30.dp))
                .clip(CircleShape)
                .background(ink(if (active) 0.18f else if (hovered && enabled) 0.1f else 0f))
                .hoverable(interaction)
                .clickable(interactionSource = interaction, indication = null, enabled = enabled, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                icon,
                contentDescription = label,
                tint = ink(if (!enabled) 0.3f else if (active || hovered) 1f else 0.72f),
                modifier = Modifier.size(size).scale(scale),
            )
        }
    }
}

/** A high-contrast frosted glass disc around a symbol or a couple of letters, brighter while on. */
@Composable
internal fun GlassDisc(
    label: String,
    icon: ImageVector? = null,
    text: String? = null,
    active: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed && enabled) 0.92f else 1f)
    val tint = when {
        active -> Color.White.copy(alpha = 0.28f)
        hovered && enabled -> Color.White.copy(alpha = 0.20f)
        else -> Color.White.copy(alpha = 0.12f)
    }
    val rim = Color.White.copy(alpha = if (active) 0.36f else if (hovered && enabled) 0.26f else 0.18f)
    Tip(label) {
        Box(
            modifier = Modifier
                .size(42.dp)
                .scale(scale)
                .glass(CircleShape, tint = tint, blur = 20.dp, borderColor = rim)
                .hoverable(interaction)
                .clickable(interactionSource = interaction, indication = null, enabled = enabled, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            val contentTint = ink(if (enabled) 1f else 0.38f)
            if (icon != null) {
                Icon(icon, contentDescription = label, tint = contentTint, modifier = Modifier.size(20.dp))
            } else if (text != null) {
                val style = if (text.length > 2) MaterialTheme.typography.labelMedium else MaterialTheme.typography.titleMedium
                Text(text, style = style.copy(fontWeight = FontWeight.Bold), color = contentTint)
            }
        }
    }
}

@Composable
internal fun PlayPill(enabled: Boolean = true, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Row(
        modifier = Modifier
            .height(42.dp)
            .clip(CircleShape)
            .background(ink(if (!enabled) 0.4f else if (hovered) 0.90f else 1f))
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, enabled = enabled, onClick = onClick)
            .padding(start = 20.dp, end = 26.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(Icons.Rounded.PlayArrow, contentDescription = null, tint = Color.Black, modifier = Modifier.size(22.dp))
        Text("Play", style = MaterialTheme.typography.titleSmall, color = Color.Black)
    }
}

/** A labelled capsule: white for the main choice, grey for the others. */
@Composable
internal fun PillButton(
    label: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    primary: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val content = if (primary) Color.Black else Color.White
    val contentAlpha = if (enabled || primary) 1f else 0.4f
    val bg = when {
        primary -> ink(if (!enabled) 0.4f else if (hovered) 0.90f else 1f)
        hovered && enabled -> ink(0.18f)
        else -> ink(0.12f)
    }
    Row(
        modifier = modifier
            .height(34.dp)
            .clip(CircleShape)
            .background(bg)
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, enabled = enabled, onClick = onClick)
            .padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
    ) {
        if (icon != null) Icon(icon, contentDescription = null, tint = content.copy(alpha = contentAlpha), modifier = Modifier.size(16.dp))
        Text(label, style = MaterialTheme.typography.labelLarge, color = content.copy(alpha = contentAlpha), maxLines = 1)
    }
}

/** Two or three choices in one capsule, a lighter pill behind the chosen one. */
@Composable
internal fun PillSwitch(options: List<String>, selected: Int, modifier: Modifier = Modifier, onSelect: (Int) -> Unit) {
    Row(modifier.clip(CircleShape).background(ink(0.1f)).padding(3.dp)) {
        options.forEachIndexed { index, label ->
            val interaction = remember { MutableInteractionSource() }
            val hovered by interaction.collectIsHoveredAsState()
            Text(
                label,
                style = MaterialTheme.typography.labelLarge,
                color = ink(if (index == selected) 1f else if (hovered) 0.85f else 0.65f),
                modifier = Modifier
                    .clip(CircleShape)
                    .background(ink(if (index == selected) 0.2f else if (hovered) 0.08f else 0f))
                    .hoverable(interaction)
                    .clickable(interactionSource = interaction, indication = null) { onSelect(index) }
                    .padding(horizontal = 16.dp, vertical = 6.dp),
            )
        }
    }
}

/** Filter chips and the like: one line of capsules, the chosen one white. */
@Composable
internal fun ChoiceChip(label: String, selected: Boolean, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Text(
        label,
        style = MaterialTheme.typography.labelLarge,
        color = if (selected) Color.Black else Color.White,
        maxLines = 1,
        modifier = Modifier
            .clip(CircleShape)
            .background(if (selected) Color.White else ink(if (hovered) 0.16f else 0.1f))
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 7.dp),
    )
}

@Composable
internal fun Toggle(on: Boolean, onChange: (Boolean) -> Unit) = Switch(
    on, onChange,
    colors = SwitchDefaults.colors(
        checkedThumbColor = Color.Black, checkedTrackColor = Color.White,
        uncheckedThumbColor = ink(0.7f), uncheckedTrackColor = ink(0.14f), uncheckedBorderColor = Color.Transparent,
    ),
)

@Composable
internal fun Tip(text: String, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val windowFocused = LocalWindowInfo.current.isWindowFocused
    val density = LocalDensity.current
    var hovered by remember { mutableStateOf(false) }
    var visible by remember { mutableStateOf(false) }

    LaunchedEffect(hovered, windowFocused, text) {
        if (hovered && windowFocused) {
            delay(700L)
            visible = true
        } else {
            visible = false
        }
    }
    DisposableEffect(Unit) {
        onDispose {
            hovered = false
            visible = false
        }
    }

    Box(
        modifier = modifier.pointerInput(Unit) {
            awaitPointerEventScope {
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    when (event.type) {
                        PointerEventType.Enter -> hovered = true
                        PointerEventType.Exit -> {
                            hovered = false
                            visible = false
                        }
                        PointerEventType.Press -> {
                            hovered = false
                            visible = false
                        }
                        else -> Unit
                    }
                }
            }
        },
    ) {
        content()
        if (visible && windowFocused) {
            val gapPx = with(density) { 6.dp.roundToPx() }
            val marginPx = with(density) { 8.dp.roundToPx() }
            val provider = remember(gapPx, marginPx) {
                object : PopupPositionProvider {
                    override fun calculatePosition(
                        anchorBounds: IntRect,
                        windowSize: IntSize,
                        layoutDirection: LayoutDirection,
                        popupContentSize: IntSize,
                    ): IntOffset {
                        val x = (anchorBounds.left + (anchorBounds.width - popupContentSize.width) / 2)
                            .coerceIn(marginPx, (windowSize.width - popupContentSize.width - marginPx).coerceAtLeast(marginPx))
                        val aboveY = anchorBounds.top - popupContentSize.height - gapPx
                        val y = if (aboveY >= marginPx) {
                            aboveY
                        } else {
                            (anchorBounds.bottom + gapPx).coerceIn(
                                marginPx,
                                (windowSize.height - popupContentSize.height - marginPx).coerceAtLeast(marginPx),
                            )
                        }
                        return IntOffset(x, y)
                    }
                }
            }
            Popup(
                popupPositionProvider = provider,
                properties = PopupProperties(focusable = false),
            ) {
                Text(
                    text,
                    style = MaterialTheme.typography.bodySmall,
                    color = Color.White,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .background(Color(0xEB222226))
                        .border(1.dp, ink(0.16f), RoundedCornerShape(6.dp))
                        .padding(horizontal = 8.dp, vertical = 5.dp),
                )
            }
        }
    }
}

// endregion

// region Tracks and fields

/** A slim bar that thickens under the pointer. [onEnd] is where a drag or click lets go. */
@Composable
internal fun SlimTrack(
    fraction: Float,
    modifier: Modifier = Modifier,
    thin: Dp = 4.dp,
    thick: Dp = 6.dp,
    onEnd: (Float) -> Unit = {},
    onChange: (Float) -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    var dragging by remember { mutableStateOf(false) }
    val height by animateDpAsState(if (hovered || dragging) thick else thin)
    val change by rememberUpdatedState(onChange)
    val end by rememberUpdatedState(onEnd)
    Box(
        modifier = modifier
            .height(maxOf(thick + 8.dp, 14.dp))
            .hoverable(interaction)
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown()
                    down.consume()
                    fun at(x: Float) = (x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                    var value = at(down.position.x)
                    dragging = true
                    change(value)
                    while (true) {
                        val pointer = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                        if (!pointer.pressed) break
                        if (pointer.positionChanged()) {
                            value = at(pointer.position.x)
                            change(value)
                            pointer.consume()
                        }
                    }
                    dragging = false
                    end(value)
                }
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(Modifier.fillMaxWidth().height(height).clip(CircleShape).background(ink(0.2f))) {
            Box(Modifier.fillMaxWidth(fraction.coerceIn(0f, 1f)).fillMaxHeight().clip(CircleShape).background(ink(0.88f)))
        }
    }
}

/** Set while a text field has the keyboard, so the player's own keys keep out of the way. */
internal object Typing {
    private var fields by mutableIntStateOf(0)
    val active: Boolean get() = fields > 0

    fun change(by: Int) {
        fields = (fields + by).coerceAtLeast(0)
    }
}

@Composable
internal fun InputField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    clearable: Boolean = false,
    singleLine: Boolean = true,
    style: TextStyle = MaterialTheme.typography.bodyMedium,
    focusAtStart: Boolean = false,
    hidden: Boolean = false,
    onSubmit: (() -> Unit)? = null,
) {
    var focused by remember { mutableStateOf(false) }
    val requester = remember { FocusRequester() }
    if (focusAtStart) LaunchedEffect(Unit) { requester.requestFocus() }
    DisposableEffect(focused) {
        if (focused) Typing.change(1)
        onDispose { if (focused) Typing.change(-1) }
    }
    Row(
        modifier = modifier
            .clip(RoundedCornerShape(10.dp))
            .background(ink(if (focused) 0.13f else 0.1f))
            .border(1.dp, ink(if (focused) 0.38f else 0.12f), RoundedCornerShape(10.dp))
            .padding(horizontal = 12.dp, vertical = 9.dp),
        verticalAlignment = if (singleLine) Alignment.CenterVertically else Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (icon != null) Icon(icon, contentDescription = null, tint = ink(0.55f), modifier = Modifier.size(17.dp))
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = singleLine,
            visualTransformation = if (hidden) PasswordVisualTransformation() else VisualTransformation.None,
            textStyle = style.copy(color = Color.White),
            cursorBrush = SolidColor(Color.White),
            decorationBox = { field ->
                Box(contentAlignment = if (singleLine) Alignment.CenterStart else Alignment.TopStart) {
                    if (value.isEmpty()) Text(placeholder, style = style, color = ink(0.45f), maxLines = if (singleLine) 1 else 4)
                    field()
                }
            },
            modifier = Modifier
                .weight(1f)
                .focusRequester(requester)
                .onFocusChanged { focused = it.isFocused }
                .onPreviewKeyEvent { event ->
                    val enter = event.key == Key.Enter || event.key == Key.NumPadEnter
                    if (onSubmit != null && enter && event.type == KeyEventType.KeyDown) {
                        onSubmit()
                        true
                    } else {
                        false
                    }
                },
        )
        if (clearable && value.isNotEmpty()) {
            Icon(
                Icons.Rounded.Cancel,
                contentDescription = "Clear",
                tint = ink(0.55f),
                modifier = Modifier.size(17.dp).clip(CircleShape).clickable { onValueChange("") },
            )
        }
    }
}

@Composable
internal fun SearchField(value: String, onValueChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier, focusAtStart: Boolean = false, onSubmit: (() -> Unit)? = null) =
    InputField(value, onValueChange, placeholder, modifier, icon = Icons.Rounded.Search, clearable = true, focusAtStart = focusAtStart, onSubmit = onSubmit)

// endregion

// region Songs and cards

/** One song in a list: its number or cover, the title over the artist and length, and the ••• menu. */
@Composable
internal fun SongRow(
    song: Song,
    playing: Boolean,
    onClick: () -> Unit,
    onMenu: (() -> Unit)?,
    modifier: Modifier = Modifier,
    number: Int? = null,
    /** Extra buttons, there while the pointer is on the row. */
    onHover: @Composable () -> Unit = {},
) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(ink(if (playing) 0.12f else if (hovered) 0.06f else 0f))
            .contextClick(onMenu)
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (number != null) {
            Text(
                "$number",
                style = MaterialTheme.typography.bodyMedium,
                color = ink(if (playing) 1f else 0.5f),
                textAlign = TextAlign.Center,
                modifier = Modifier.width(30.dp),
            )
        } else {
            Cover(song.thumbnailUrl, Modifier.size(42.dp), pixels = 120, corner = 6.dp)
        }
        Column(Modifier.weight(1f)) {
            Text(song.title, style = MaterialTheme.typography.titleSmall, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val detail = listOfNotNull(song.artist, song.durationText, song.offeredQuality).filter { it.isNotBlank() }.joinToString(" • ")
            if (detail.isNotEmpty()) {
                Text(detail, style = MaterialTheme.typography.bodySmall, color = ink(0.6f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (hovered) onHover()
        if (onMenu != null) IconAction(Icons.Rounded.MoreHoriz, "More", size = 18.dp, onClick = onMenu)
    }
}

@Composable
internal fun ItemCard(item: ShelfItem, modifier: Modifier = Modifier, circle: Boolean = false, aspect: Float = 1f, onMenu: (() -> Unit)? = null, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(ink(if (hovered) 0.06f else 0f))
            .contextClick(onMenu)
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(4.dp),
        horizontalAlignment = if (circle) Alignment.CenterHorizontally else Alignment.Start,
    ) {
        Cover(item.thumbnailUrl, Modifier.fillMaxWidth().aspectRatio(aspect), pixels = 400, corner = 10.dp, circle = circle)
        Spacer(Modifier.height(8.dp))
        Text(item.title, style = MaterialTheme.typography.titleSmall, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (item.subtitle.isNotBlank()) {
            Text(item.subtitle, style = MaterialTheme.typography.bodySmall, color = ink(0.6f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
internal fun CardGroup(title: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (title != null) Text(title, style = MaterialTheme.typography.labelMedium, color = ink(0.62f), modifier = Modifier.padding(start = 14.dp))
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(ink(0.07f)), content = content)
    }
}

@Composable
internal fun CardDivider() = Box(Modifier.fillMaxWidth().padding(horizontal = 14.dp).height(1.dp).background(ink(0.09f)))

/** With [onOpen], an arrow after the words, and a click leads to the rest. */
@Composable
internal fun SectionTitle(text: String, modifier: Modifier = Modifier, onOpen: (() -> Unit)? = null) {
    val title = modifier.padding(horizontal = Gutter, vertical = 8.dp)
    if (onOpen == null) return Text(text, style = MaterialTheme.typography.titleLarge, color = Color.White, modifier = title)
    Row(title.clickable(remember { MutableInteractionSource() }, indication = null, onClick = onOpen), verticalAlignment = Alignment.CenterVertically) {
        Text(text, style = MaterialTheme.typography.titleLarge, color = Color.White)
        Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = "See All", tint = ink(0.5f), modifier = Modifier.size(24.dp))
    }
}

/** A titled row of covers that scrolls sideways. */
@Composable
internal fun CardShelf(title: String, items: List<ShelfItem>, circles: Boolean = false, wide: Boolean = false, onOpen: (() -> Unit)? = null, onMenu: ((ShelfItem) -> Unit)? = null, onClick: (ShelfItem) -> Unit) {
    Column(Modifier.fillMaxWidth().padding(bottom = 20.dp)) {
        SectionTitle(title, onOpen = onOpen)
        ShelfRow(
            contentPadding = PaddingValues(horizontal = Gutter),
            horizontalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            itemsIndexed(items, key = { index, item -> "${item.browseId ?: item.videoId}_$index" }) { _, item ->
                ItemCard(item, Modifier.width(if (wide) 240.dp else 160.dp), circle = circles, aspect = if (wide) 16f / 9f else 1f, onMenu = onMenu?.let { menu -> { menu(item) } }) { onClick(item) }
            }
        }
    }
}

/** Arrows over the ends of a sideways shelf, and shift or sideways wheel scrolling. */
internal object ShelfArrows : ShelfRowChrome {
    @OptIn(ExperimentalComposeUiApi::class)
    @Composable
    override fun Wrap(state: LazyListState, row: @Composable () -> Unit) {
        val scope = rememberCoroutineScope()
        val interaction = remember { MutableInteractionSource() }
        val hovered by interaction.collectIsHoveredAsState()
        Box(
            Modifier.fillMaxWidth().hoverable(interaction).pointerInput(state) {
                awaitPointerEventScope {
                    while (true) {
                        val event = awaitPointerEvent(PointerEventPass.Initial)
                        if (event.type != PointerEventType.Scroll || event.changes.any { it.isConsumed }) continue
                        val x = event.changes.sumOf { it.scrollDelta.x.toDouble() }.toFloat()
                        val y = event.changes.sumOf { it.scrollDelta.y.toDouble() }.toFloat()
                        val delta = if (abs(x) > abs(y)) x else if (event.keyboardModifiers.isShiftPressed) y else 0f
                        if (delta != 0f) {
                            state.dispatchRawDelta(delta * 64f)
                            event.changes.forEach { it.consume() }
                        }
                    }
                }
            },
        ) {
            row()
            if (hovered && state.canScrollBackward) {
                Arrow(Icons.AutoMirrored.Rounded.KeyboardArrowLeft, "Scroll Left", Modifier.align(Alignment.CenterStart)) {
                    scope.launch { state.animateScrollBy(-520f) }
                }
            }
            if (hovered && state.canScrollForward) {
                Arrow(Icons.AutoMirrored.Rounded.KeyboardArrowRight, "Scroll Right", Modifier.align(Alignment.CenterEnd)) {
                    scope.launch { state.animateScrollBy(520f) }
                }
            }
        }
    }

    @Composable
    private fun Arrow(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
        val interaction = remember { MutableInteractionSource() }
        val hovered by interaction.collectIsHoveredAsState()
        Box(
            modifier
                .padding(horizontal = 8.dp)
                .size(34.dp)
                .clip(CircleShape)
                .background(if (hovered) Color(0xF028282C) else Color(0xE01A1A1E))
                .border(1.dp, ink(if (hovered) 0.24f else 0.14f), CircleShape)
                .hoverable(interaction)
                .clickable(interactionSource = interaction, indication = null, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, contentDescription = label, tint = Color.White, modifier = Modifier.size(22.dp))
        }
    }
}

// endregion

// region Page states

/** Fills the page with what it's given in the middle, clear of the toolbar and the player bar. */
internal fun Modifier.centred(padding: PaddingValues): Modifier = fillMaxSize().padding(padding).wrapContentHeight()

@Composable
internal fun LoadingState(modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().padding(64.dp), contentAlignment = Alignment.Center) {
        com.music.ondelo.ui.components.OndeloLoadingMark(size = 40.dp, color = Color.White)
    }
}

@Composable
internal fun MessageState(
    icon: ImageVector,
    title: String,
    detail: String? = null,
    modifier: Modifier = Modifier,
    action: String? = null,
    onAction: () -> Unit = {},
) {
    Column(
        modifier.fillMaxWidth().padding(horizontal = 40.dp, vertical = 64.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(icon, contentDescription = null, tint = ink(0.45f), modifier = Modifier.size(42.dp))
        Spacer(Modifier.height(4.dp))
        Text(title, style = MaterialTheme.typography.titleLarge, color = Color.White, textAlign = TextAlign.Center)
        if (detail != null) Text(detail, style = MaterialTheme.typography.bodyMedium, color = ink(0.6f), textAlign = TextAlign.Center)
        if (action != null) PillButton(action, Modifier.padding(top = 10.dp), primary = true, onClick = onAction)
    }
}

// endregion

internal fun formatTime(ms: Long): String {
    val total = (ms / 1000).coerceAtLeast(0)
    val seconds = (total % 60).toString().padStart(2, '0')
    val minutes = total / 60
    return if (minutes >= 60) "${minutes / 60}:${(minutes % 60).toString().padStart(2, '0')}:$seconds" else "$minutes:$seconds"
}

/** What an addon says it has this song in. */
private val Song.offeredQuality: String?
    get() = when {
        sourceHiRes -> "Hi-Res Lossless"
        sourceQuality == "LOSSLESS" -> "Lossless"
        else -> null
    }
