package com.dowsemac.companion

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

data class IndexedFile(
    val id: String, val title: String, val kind: String, val folder: String,
    val modified: String, val page: Int, val total: Int, val locator: String,
    val label: String, val snippet: String, val keywords: String, val asset: String
) {
    val symbol: ImageVector
        get() = when (kind) {
            "PDFs" -> Icons.Default.List
            "Screenshots" -> Icons.Default.AccountBox
            "Docs" -> Icons.Default.Edit
            else -> Icons.Default.PlayArrow
        }
    fun matches(query: String): Boolean {
        val corpus = "$title $folder $snippet $keywords"
        return query.split(Regex("[^\\p{L}\\p{N}]+")).filter(String::isNotBlank)
            .all { word -> corpus.contains(word, ignoreCase = true) }
    }
}

data class Intake(val id: String, val title: String, val name: String)

class MainActivity : ComponentActivity() {
    private val entries = mutableStateListOf<Intake>()
    private var incoming by mutableStateOf<Pair<String, Uri?>?>(null)
    private var notice by mutableStateOf<String?>(null)
    private val preferences by lazy { getSharedPreferences("companion", MODE_PRIVATE) }
    private val inboxFolder by lazy { File(filesDir, "inbox").apply { mkdirs() } }
    val files by lazy {
        val json = JSONArray(assets.open("library.json").bufferedReader().use { it.readText() })
        List(json.length()) { i ->
            val f = json.getJSONObject(i)
            IndexedFile(f.getString("id"), f.getString("title"), f.getString("kind"),
                f.getString("folder"), f.getString("modified"), f.getInt("page"), f.getInt("total"),
                f.getString("locator"), f.getString("label"), f.getString("snippet"), f.getString("keywords"), f.getString("asset"))
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val index = runCatching { JSONArray(File(inboxFolder, "queue.json").readText()) }.getOrElse { JSONArray() }
        for (i in 0 until index.length()) {
            val row = index.getJSONObject(i)
            entries.add(Intake(row.getString("id"), row.getString("title"), row.getString("name")))
        }
        if (savedInstanceState == null) readShare(intent)
        val previewScreen = if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) intent.getStringExtra("screen") else null
        setContent { DowseTheme { App(previewScreen) } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        readShare(intent)
    }

    @Suppress("DEPRECATION")
    private fun readShare(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND) return
        val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        incoming = if (uri != null) filename(uri) to uri else text?.let { it to null }
    }

    fun filename(uri: Uri): String = runCatching {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull() ?: "Shared file"

    fun addToQueue(title: String, extension: String, write: (File) -> Unit) {
        val id = UUID.randomUUID().toString()
        val name = id + "." + extension.filter(Char::isLetterOrDigit).take(12).ifBlank { "bin" }
        val content = File(inboxFolder, name)
        runCatching {
            write(content)
            val newEntry = Intake(id, title, name)
            val json = JSONArray()
            (listOf(newEntry) + entries).forEach { entry ->
                json.put(JSONObject().put("id", entry.id).put("title", entry.title).put("name", entry.name))
            }
            val file = android.util.AtomicFile(File(inboxFolder, "queue.json"))
            val stream = file.startWrite()
            try {
                stream.write(json.toString().toByteArray())
                file.finishWrite(stream)
            } catch (e: Exception) {
                file.failWrite(stream)
                throw e
            }
            entries.add(0, newEntry)
        }.onFailure {
            content.delete()
            notice = "The item couldn’t be saved on this device."
        }
    }

    fun enqueueUri(uri: Uri, name: String = filename(uri)) {
        addToQueue(name, name.substringAfterLast('.', "bin")) { result ->
            requireNotNull(contentResolver.openInputStream(uri)).use { input ->
                result.outputStream().use { output -> input.copyTo(output) }
            }
        }
    }

    fun showNotice(message: String) { notice = message }

    @Composable
    private fun App(previewScreen: String?) {
        var demo by rememberSaveable {
            mutableStateOf(previewScreen?.let { it != "pairing" } ?: preferences.getBoolean("demo", false))
        }
        var tab by rememberSaveable {
            mutableIntStateOf(listOf("search", "ask", "inbox", "settings").indexOf(previewScreen).coerceAtLeast(0))
        }
        var offline by rememberSaveable { mutableStateOf(false) }
        var cache by rememberSaveable { mutableStateOf(preferences.getBoolean("cache", false)) }
        var fileID by rememberSaveable { mutableStateOf(if (previewScreen == "viewer") files.firstOrNull()?.id else null) }
        val opened = files.firstOrNull { it.id == fileID }
        val haptic = LocalHapticFeedback.current
        val savedScreens = rememberSaveableStateHolder()
        val openFile: (IndexedFile) -> Unit = {
            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            fileID = it.id
        }
        BackHandler(enabled = fileID != null || (demo && tab != 0)) {
            if (fileID != null) fileID = null else tab = 0
        }
        when {
            opened != null -> PreviewScreen(opened) { fileID = null }
            !demo -> PairingScreen {
                preferences.edit().putBoolean("demo", true).apply()
                offline = false
                tab = 0
                demo = true
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            }
            else -> Scaffold(
                topBar = { DowseBar(tabNames[tab]) },
                bottomBar = {
                    NavigationBar {
                        tabNames.forEachIndexed { index, name ->
                            NavigationBarItem(selected = index == tab, onClick = { tab = index },
                                icon = { Icon(tabIcons[index], contentDescription = null) },
                                label = { Text(name) })
                        }
                    }
                }
            ) { padding ->
                val modifier = Modifier.padding(padding).fillMaxSize()
                savedScreens.SaveableStateProvider(tabNames[tab]) {
                    when (tab) {
                        0 -> SearchScreen(files, offline, modifier, openFile)
                        1 -> AskScreen(files, offline, modifier, previewScreen == "ask", openFile)
                        2 -> InboxScreen(this, entries, modifier)
                        else -> SettingsScreen(offline, cache, modifier, { offline = it }, {
                            cache = it
                            preferences.edit().putBoolean("cache", it).apply()
                        }) {
                            demo = false
                            preferences.edit().putBoolean("demo", false).apply()
                        }
                    }
                }
            }
        }
        incoming?.let { (value, uri) ->
            AlertDialog(
                onDismissRequest = { incoming = null },
                title = { Text("Add to Dowse Inbox?") },
                text = { Text(value, maxLines = 5, overflow = TextOverflow.Ellipsis) },
                confirmButton = {
                    TextButton(onClick = {
                        if (uri != null) enqueueUri(uri, value)
                        else addToQueue(value.take(65), "txt") { it.writeText(value) }
                        incoming = null
                        tab = 2
                    }) { Text("Add to queue") }
                },
                dismissButton = { TextButton(onClick = { incoming = null }) { Text("Cancel") } }
            )
        }
        notice?.let { message ->
            AlertDialog(onDismissRequest = { notice = null }, title = { Text("Dowse") }, text = { Text(message) },
                confirmButton = { TextButton(onClick = { notice = null }) { Text("OK") } })
        }
    }
}

private val tabNames = listOf("Search", "Ask", "Inbox", "Settings")
private val tabIcons = listOf(Icons.Default.Search, Icons.Default.Email, Icons.Default.List, Icons.Default.Settings)
val oreStroke = Color(0xFFC99A2E)
private val light = lightColorScheme(
    primary = Color(0xFF755015), onPrimary = Color.White,
    primaryContainer = Color(0xFFF4E2B2), onPrimaryContainer = Color(0xFF312206),
    background = Color(0xFFF8F8F6), surface = Color(0xFFF8F8F6), surfaceContainer = Color(0xFFEEEEEA),
    surfaceContainerLow = Color.White, surfaceVariant = Color(0xFFEDEDE9),
    onSurface = Color(0xFF20211F), onSurfaceVariant = Color(0xFF575851), outlineVariant = Color(0xFFD9D9D2),
    secondaryContainer = Color(0xFFF0E1BD), onSecondaryContainer = Color(0xFF2C2210)
)
private val dark = darkColorScheme(
    primary = Color(0xFFE5B84B), onPrimary = Color(0xFF2B1D06),
    primaryContainer = Color(0xFF3A2E15), onPrimaryContainer = Color(0xFFF8D889),
    background = Color(0xFF141513), surface = Color(0xFF141513), surfaceContainer = Color(0xFF20211F),
    surfaceContainerLow = Color(0xFF1B1C1A), surfaceVariant = Color(0xFF2C2D29),
    onSurface = Color(0xFFEDEDE7), onSurfaceVariant = Color(0xFFC3C3B9), outlineVariant = Color(0xFF3C3D36),
    secondaryContainer = Color(0xFF3A2E15), onSecondaryContainer = Color(0xFFF8D889)
)

@Composable
fun DowseTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) dark else light) {
        Surface(Modifier.fillMaxSize(), content = content)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DowseBar(title: String, back: (() -> Unit)? = null, actions: @Composable RowScope.() -> Unit = {}) {
    TopAppBar(
        title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.semantics { heading() }) },
        navigationIcon = {
            if (back != null) IconButton(onClick = back) { Icon(Icons.Default.ArrowBack, "Back") }
        },
        actions = actions
    )
}

@Composable
private fun PairingScreen(enter: () -> Unit) {
    var mode by rememberSaveable { mutableStateOf("") }
    var code by rememberSaveable { mutableStateOf("") }
    var address by rememberSaveable { mutableStateOf("") }
    var error by rememberSaveable { mutableStateOf("") }
    var imagePicker by rememberSaveable { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    Box(Modifier.fillMaxSize().safeDrawingPadding(), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 480.dp).verticalScroll(rememberScrollState()).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(22.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                Image(painterResource(R.drawable.dowse_mark), null, Modifier.size(35.dp))
                Text("Dowse", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            }
            Spacer(Modifier.height(14.dp))
            Surface(Modifier.fillMaxWidth().height(143.dp), shape = RoundedCornerShape(24.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
                val ink = MaterialTheme.colorScheme.onSurface
                val gold = MaterialTheme.colorScheme.primary
                Box(contentAlignment = Alignment.Center) {
                    Canvas(Modifier.size(225.dp, 84.dp)) {
                        val sx = size.width / 225f
                        val sy = size.height / 84f
                        drawRoundRect(ink, Offset(12*sx, 14*sy), Size(96*sx, 58*sy),
                            CornerRadius(5*sx), style = Stroke(1.6.dp.toPx()))
                        drawLine(ink, Offset(2*sx, 77*sy), Offset(118*sx, 77*sy), 1.6.dp.toPx())
                        drawRoundRect(ink, Offset(173*sx, 9*sy), Size(40*sx, 68*sy),
                            CornerRadius(7*sx), style = Stroke(1.6.dp.toPx()))
                        drawLine(ink, Offset(187*sx, 15*sy), Offset(199*sx, 15*sy), 1.6.dp.toPx())
                        repeat(5) { drawCircle(gold, 1.8.dp.toPx(), Offset((122 + it * 9)*sx, 44*sy)) }
                    }
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Connect to your Mac", style = MaterialTheme.typography.headlineMedium,
                    fontWeight = FontWeight.SemiBold, modifier = Modifier.semantics { heading() })
                Text("Open Dowse on your Mac and choose Settings → Phone. Keep both devices on the same Wi-Fi or Tailscale network.",
                    style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { imagePicker = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                    Icon(Icons.Default.AccountBox, null, Modifier.size(19.dp))
                    Spacer(Modifier.width(9.dp))
                    Text("Scan QR Code")
                }
                OutlinedButton(onClick = { error = ""; mode = "Enter 6-digit code" }, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                    Text("Enter 6-digit code")
                }
                TextButton(onClick = enter, modifier = Modifier.fillMaxWidth()) { Text("Explore sample library") }
            }
            HorizontalDivider()
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Icon(Icons.Default.Lock, null, Modifier.size(17.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text("Local HTTPS. No cloud account. Paired sessions expire after 30 days.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    PairingCameraDialog(imagePicker) { imagePicker = false }
    if (mode.isNotEmpty()) {
        AlertDialog(
            onDismissRequest = { mode = "" },
            title = { Text(mode) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.verticalScroll(rememberScrollState())) {
                    OutlinedTextField(code, { code = it.filter { digit -> digit in '0'..'9' }.take(6) }, label = { Text("6-digit code") },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), singleLine = true)
                    OutlinedTextField(address, { address = it }, label = { Text("Local HTTPS address") },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri), singleLine = true)
                    if (error.isNotEmpty()) Text(error, color = MaterialTheme.colorScheme.error)
                }
            },
            confirmButton = {
                TextButton(enabled = code.length == 6 && address.isNotBlank(), onClick = {
                    focus.clearFocus()
                    val parsed = Uri.parse(address.trim())
                    error = if (parsed.scheme == "https" && !parsed.host.isNullOrBlank()) {
                        "A pairing service is unavailable in this build. You can explore the sample library."
                    } else "Enter the HTTPS address shown on your Mac."
                }) { Text("Connect") }
            },
            dismissButton = { TextButton(onClick = { mode = "" }) { Text("Cancel") } }
        )
    }
}

@Composable
private fun ConnectionIndicator(offline: Boolean) {
    val color = if (offline) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainer
    Surface(color = color, shape = CircleShape) {
        Row(Modifier.padding(horizontal = 11.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Box(Modifier.size(6.dp).background(if (offline) oreStroke else MaterialTheme.colorScheme.onSurfaceVariant, CircleShape))
            Text(if (offline) "Offline · check Wi-Fi or Tailscale" else "Sample library · MacBook Pro",
                style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun SearchScreen(files: List<IndexedFile>, offline: Boolean, modifier: Modifier, open: (IndexedFile) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    var filter by rememberSaveable { mutableStateOf("All") }
    val focus = LocalFocusManager.current
    val matches = files.filter { (filter == "All" || it.kind == filter) && it.matches(query) }
    Column(modifier.verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        ConnectionIndicator(offline)
        OutlinedTextField(query, { query = it }, modifier = Modifier.fillMaxWidth(),
            placeholder = { Text("Search files or text") }, singleLine = true, shape = RoundedCornerShape(17.dp),
            leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
            trailingIcon = {
                if (query.isNotEmpty()) IconButton(onClick = { query = "" }) { Icon(Icons.Default.Close, "Clear search") }
            },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }))
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            listOf("All", "PDFs", "Screenshots", "Docs", "Audio/Video").forEach { item ->
                FilterChip(selected = filter == item, onClick = { filter = item }, label = { Text(item) })
            }
        }
        if (query.isBlank() && filter == "All") {
            Column {
                Text("Try a search", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SuggestionChip(onClick = { query = "lease" }, label = { Text("Lease renewal") })
                    SuggestionChip(onClick = { query = "invoice" }, label = { Text("Invoices") })
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(if (query.isBlank()) "Recent files" else "Results", modifier = Modifier.weight(1f).semantics { heading() },
                style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            Text(matches.size.toString(), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (matches.isEmpty()) {
            EmptyMessage("No matching files", "Try fewer words or choose a different file type.")
        } else {
            Surface(shape = RoundedCornerShape(17.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Column {
                    matches.forEachIndexed { index, file ->
                        FileRow(file, query) { focus.clearFocus(); open(file) }
                        if (index < matches.lastIndex) HorizontalDivider(Modifier.padding(start = 60.dp))
                    }
                }
            }
        }
    }
}

@Composable
fun Location(text: String) {
    Surface(shape = RoundedCornerShape(6.dp), color = MaterialTheme.colorScheme.primaryContainer) {
        Text(text, Modifier.padding(horizontal = 7.dp, vertical = 4.dp), style = MaterialTheme.typography.labelSmall,
            fontFamily = FontFamily.Monospace, color = MaterialTheme.colorScheme.onPrimaryContainer)
    }
}

@Composable
private fun FileRow(file: IndexedFile, query: String = "", action: () -> Unit) {
    val ink = MaterialTheme.colorScheme.primary
    val highlight = MaterialTheme.colorScheme.primaryContainer
    fun marked(value: String) = buildAnnotatedString {
        var remaining = value
        val needle = query.trim()
        while (remaining.isNotEmpty()) {
            val index = if (needle.isBlank()) -1 else remaining.indexOf(needle, ignoreCase = true)
            if (index < 0) { append(remaining); break }
            append(remaining.take(index))
            withStyle(SpanStyle(color = ink, background = highlight)) { append(remaining.substring(index, index + needle.length)) }
            remaining = remaining.drop(index + needle.length)
        }
    }
    Surface(onClick = action, color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.spacedBy(11.dp)) {
            Box(Modifier.size(37.dp, 43.dp).background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(8.dp)),
                contentAlignment = Alignment.Center) {
                Icon(file.symbol, null, Modifier.size(20.dp), tint = ink)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(marked(file.title), style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                    Location(file.locator)
                }
                Text(marked(file.snippet), style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text("~/" + file.folder + "  ·  " + file.modified, style = MaterialTheme.typography.labelSmall,
                    fontFamily = FontFamily.Monospace, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
fun EmptyMessage(title: String, body: String) {
    Column(Modifier.fillMaxWidth().padding(vertical = 23.dp, horizontal = 15.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(9.dp)) {
        Icon(Icons.Default.Search, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        Text(body, style = MaterialTheme.typography.bodyMedium, textAlign = TextAlign.Center,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

private val suggestions = listOf("When is my lease renewal deadline?", "Find the warranty on my monitor", "What is due on the Studio North invoice?")
private val intents = mapOf(
    "lease" to listOf(listOf("lease", "apartment"), listOf("renewal", "deadline", "notice")),
    "warranty" to listOf(listOf("monitor", "display"), listOf("warranty", "expires")),
    "invoice" to listOf(listOf("invoice", "bill"), listOf("due", "amount", "payment")),
    "screenshot" to listOf(listOf("order", "screenshot"), listOf("delivery", "arrive")),
    "meeting" to listOf(listOf("revised proof", "check-in"), listOf("when", "due", "friday")),
    "field" to listOf(listOf("site visit", "field notes"), listOf("where", "entrance", "location"))
)
@Composable
private fun AskScreen(files: List<IndexedFile>, offline: Boolean, modifier: Modifier, sampleAnswer: Boolean, open: (IndexedFile) -> Unit) {
    var question by rememberSaveable { mutableStateOf("") }
    var submitted by rememberSaveable { mutableStateOf(if (sampleAnswer) suggestions.first() else "") }
    var revision by rememberSaveable { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val answer = files.firstOrNull { file ->
        intents[file.id]?.all { group -> group.any { submitted.contains(it, ignoreCase = true) } } == true
    }
    LaunchedEffect(revision) {
        if (revision > 0) { loading = true; delay(320); loading = false }
    }
    fun send(text: String) {
        if (text.isBlank()) return
        focus.clearFocus()
        submitted = text.trim()
        question = ""
        revision++
    }
    Column(modifier.imePadding()) {
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(bottom = 12.dp),
            verticalArrangement = Arrangement.spacedBy(15.dp)) {
            ConnectionIndicator(offline)
            when {
                submitted.isEmpty() -> {
                    Spacer(Modifier.height(3.dp))
                    Icon(Icons.Default.Email, null, tint = MaterialTheme.colorScheme.primary)
                    Text("Ask your files", style = MaterialTheme.typography.headlineSmall, modifier = Modifier.semantics { heading() })
                    Text("Get a short answer linked to the exact page, line, or moment that supports it.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    suggestions.forEach {
                        Surface(onClick = { send(it) }, color = MaterialTheme.colorScheme.surfaceContainerLow, shape = RoundedCornerShape(12.dp)) {
                            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text(it, Modifier.weight(1f))
                                Icon(Icons.Default.ArrowBack, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
                            }
                        }
                    }
                }
                loading -> {
                    Text(submitted, style = MaterialTheme.typography.titleLarge)
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                    Text("Checking the sample library…", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                else -> {
                    Text(submitted, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                    if (answer != null) {
                        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
                            Column(Modifier.fillMaxWidth().padding(15.dp)) {
                                Text("From the sample library", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Spacer(Modifier.height(9.dp))
                                Text(answer.snippet, style = MaterialTheme.typography.titleMedium)
                                AssistChip(onClick = { open(answer) }, label = { Text("[1]  " + answer.locator, fontFamily = FontFamily.Monospace) },
                                    colors = AssistChipDefaults.assistChipColors(containerColor = MaterialTheme.colorScheme.primaryContainer))
                            }
                        }
                        Text("Sources", style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() })
                        Surface(shape = RoundedCornerShape(12.dp)) { FileRow(answer) { open(answer) } }
                    } else {
                        Text("Not found in the sample library", style = MaterialTheme.typography.titleMedium)
                        Text("There isn’t enough evidence for an answer. These files are the closest matches.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        val words = submitted.split(Regex("[^\\p{L}]+")).filter { it.length > 3 }
                        files.sortedByDescending { file -> words.count(file::matches) }.take(3).forEach { file ->
                            Surface(shape = RoundedCornerShape(12.dp)) { FileRow(file) { open(file) } }
                        }
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(question, { question = it }, modifier = Modifier.weight(1f), maxLines = 3,
                placeholder = { Text(if (submitted.isEmpty()) "Ask a question" else "Ask a follow-up") },
                shape = RoundedCornerShape(16.dp))
            IconButton(onClick = { send(question) }, enabled = question.isNotBlank(), modifier = Modifier.size(49.dp)) {
                Icon(Icons.Default.Send, "Send question", tint = if (question.isBlank()) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary)
            }
        }
    }
}
