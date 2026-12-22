package com.dowsemac.companion

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

private val OreGold = Color(0xFFF5B84A)
private val OnOre = Color(0xFF1A1408)
private val DarkCanvas = Color(0xFF0B0B0D)
private val DarkSurface = Color(0xFF18181B)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = getSharedPreferences("dowse", MODE_PRIVATE)
        val initialUrl = prefs.getString("serverUrl", "http://100.x.y.z:7842") ?: "http://100.x.y.z:7842"
        val initialToken = prefs.getString("token", null)
        val client = DowseApiClient(initialUrl, initialToken)

        setContent {
            MaterialTheme(
                colorScheme = darkColorScheme(
                    primary = OreGold,
                    onPrimary = OnOre,
                    background = DarkCanvas,
                    surface = DarkSurface
                )
            ) {
                Surface(modifier = Modifier.fillMaxSize(), color = DarkCanvas) {
                    DowseCompanionRoot(client = client, onSave = { url, tok ->
                        prefs.edit().putString("serverUrl", url).putString("token", tok).apply()
                    })
                }
            }
        }
    }
}

@Composable
fun DowseCompanionRoot(client: DowseApiClient, onSave: (String, String?) -> Unit) {
    var paired by remember { mutableStateOf(!client.token.isNullOrBlank()) }
    var serverUrl by remember { mutableStateOf(client.serverUrl) }
    var macHost by remember { mutableStateOf("Mac") }
    var code by remember { mutableStateOf("") }
    var errorText by remember { mutableStateOf<String?>(null) }
    var selectedTab by remember { mutableStateOf(0) }
    val scope = rememberCoroutineScope()

    if (!paired) {
        Column(
            modifier = Modifier.fillMaxSize().padding(24.dp),
            verticalArrangement = Arrangement.Center
        ) {
            Text("Connect to your Mac", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(8.dp))
            Text(
                "Enter your Mac's Tailscale IP (100.x.y.z:7842) or Wi-Fi URL and the 6-digit pairing code from Dowse → Settings → Phone.",
                style = MaterialTheme.typography.bodyMedium,
                color = Color(0xFF9A9AA2)
            )
            Spacer(Modifier.height(20.dp))
            OutlinedTextField(
                value = serverUrl,
                onValueChange = { serverUrl = it },
                label = { Text("Tailscale / Wi-Fi URL") },
                modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(12.dp))
            OutlinedTextField(
                value = code,
                onValueChange = { code = it },
                label = { Text("6-digit pairing code") },
                modifier = Modifier.fillMaxWidth()
            )
            if (errorText != null) {
                Spacer(Modifier.height(8.dp))
                Text(errorText!!, color = Color.Red, style = MaterialTheme.typography.bodySmall)
            }
            Spacer(Modifier.height(16.dp))
            Button(
                onClick = {
                    scope.launch {
                        try {
                            client.serverUrl = serverUrl
                            val (tok, host) = client.pair(code)
                            macHost = host
                            onSave(serverUrl, tok)
                            paired = true
                            errorText = null
                        } catch (e: Exception) {
                            errorText = "Couldn't pair. Check Tailscale/Wi-Fi, URL, and code."
                        }
                    }
                },
                modifier = Modifier.fillMaxWidth().height(48.dp)
            ) {
                Text("Pair Mac", fontWeight = FontWeight.SemiBold)
            }
        }
    } else {
        Column(modifier = Modifier.fillMaxSize()) {
            TabRow(selectedTabIndex = selectedTab) {
                Tab(selected = selectedTab == 0, onClick = { selectedTab = 0 }, text = { Text("Search") })
                Tab(selected = selectedTab == 1, onClick = { selectedTab = 1 }, text = { Text("Ask") })
                Tab(selected = selectedTab == 2, onClick = { selectedTab = 2 }, text = { Text("Connection") })
            }
            when (selectedTab) {
                0 -> SearchScreen(client)
                1 -> AskScreen(client)
                2 -> ConnectionScreen(macHost, serverUrl) {
                    client.token = null
                    onSave(serverUrl, null)
                    paired = false
                }
            }
        }
    }
}

@Composable
fun SearchScreen(client: DowseApiClient) {
    var query by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf("all") }
    var hits by remember { mutableStateOf<List<SearchHit>>(emptyList()) }
    var status by remember { mutableStateOf("Ready · Tailscale / Wi-Fi") }
    val context = LocalContext.current
    val kinds = listOf("all" to "All", "pdf" to "PDFs", "doc" to "Docs", "img" to "Images", "code" to "Code")

    // Live debounced search as you type (no Go button needed).
    LaunchedEffect(query, kind) {
        val q = query.trim()
        if (q.isEmpty()) {
            hits = emptyList()
            status = "Ready · Tailscale / Wi-Fi"
            return@LaunchedEffect
        }
        kotlinx.coroutines.delay(160)
        try {
            val (results, ms) = client.search(q, kind)
            hits = results
            status = "${results.size} matches · ${ms} ms"
        } catch (_: Exception) {
            status = "Mac unreachable (check Tailscale)"
        }
    }

    Column(modifier = Modifier.fillMaxSize().padding(16.dp)) {
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = { Text("Search your Mac's files…") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(8.dp))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            kinds.forEach { (id, label) ->
                FilterChip(
                    selected = kind == id,
                    onClick = { kind = id },
                    label = { Text(label) }
                )
            }
        }
        Spacer(Modifier.height(6.dp))
        Text(status, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, color = Color(0xFF9A9AA2))
        Spacer(Modifier.height(8.dp))
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(hits, key = { it.fileID }) { hit ->
                Card(
                    modifier = Modifier.fillMaxWidth(),
                    colors = CardDefaults.cardColors(containerColor = DarkSurface)
                ) {
                    Column(modifier = Modifier.padding(12.dp)) {
                        Text(hit.fileName, fontWeight = FontWeight.SemiBold)
                        val metaBadges = listOfNotNull(
                            hit.categoryLabel,
                            if (hit.isICloudOffloaded) "iCloud" else null,
                            hit.ext.uppercase().takeIf { it.isNotBlank() }
                        ).joinToString(" · ")
                        if (metaBadges.isNotBlank()) {
                            Spacer(Modifier.height(2.dp))
                            Text(metaBadges, color = OreGold, style = MaterialTheme.typography.labelSmall)
                        }
                        if (hit.snippet.isNotBlank()) {
                            Spacer(Modifier.height(4.dp))
                            Text(hit.snippet, style = MaterialTheme.typography.bodySmall, color = Color(0xFF9A9AA2), maxLines = 2)
                        }
                        Spacer(Modifier.height(6.dp))
                        TextButton(onClick = {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(client.fileDownloadUrl(hit.fileID, query)))
                            context.startActivity(intent)
                        }) { Text(if (hit.isICloudOffloaded) "Fetch from iCloud" else "Open / Download") }
                    }
                }
            }
        }
    }
}

@Composable
fun AskScreen(client: DowseApiClient) {
    var question by remember { mutableStateOf("") }
    var answer by remember { mutableStateOf<AskAnswer?>(null) }
    val scope = rememberCoroutineScope()

    Column(modifier = Modifier.fillMaxSize().padding(16.dp)) {
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(
                value = question,
                onValueChange = { question = it },
                placeholder = { Text("Ask across your Mac's files…") },
                modifier = Modifier.weight(1f)
            )
            Button(
                onClick = {
                    scope.launch {
                        answer = try { client.ask(question) } catch (_: Exception) {
                            AskAnswer("error", "Mac unreachable (check Tailscale).", emptyList(), 0)
                        }
                    }
                },
                modifier = Modifier.height(56.dp)
            ) { Text("Ask") }
        }
        Spacer(Modifier.height(16.dp))
        answer?.let { ans ->
            Card(colors = CardDefaults.cardColors(containerColor = DarkSurface), modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Text(ans.text, style = MaterialTheme.typography.bodyLarge)
                    Spacer(Modifier.height(8.dp))
                    Text("${ans.latencyMs} ms · No source, no answer", fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, color = Color(0xFF9A9AA2))
                    if (ans.sources.isNotEmpty()) {
                        Spacer(Modifier.height(10.dp))
                        ans.sources.forEach { src ->
                            Text(src, color = OreGold, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun ConnectionScreen(host: String, url: String, onDisconnect: () -> Unit) {
    Column(modifier = Modifier.fillMaxSize().padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Connected to $host", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        Text(url, fontFamily = FontFamily.Monospace, color = Color(0xFF9A9AA2))
        Text("Direct Tailscale or Wi-Fi connection. Zero cloud, read-only access.", style = MaterialTheme.typography.bodyMedium, color = Color(0xFF9A9AA2))
        Spacer(Modifier.height(12.dp))
        OutlinedButton(onClick = onDisconnect) { Text("Disconnect / Unpair") }
    }
}
