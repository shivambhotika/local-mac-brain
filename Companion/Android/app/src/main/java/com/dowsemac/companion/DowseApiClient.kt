package com.dowsemac.companion

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

data class SearchHit(
    val fileID: String,
    val fileName: String,
    val path: String,
    val snippet: String,
    val pageNumber: Int?
)

data class AskAnswer(
    val outcome: String,
    val text: String,
    val sources: List<String>,
    val latencyMs: Int
)

/**
 * HTTP client for Dowse's local companion server (`dowse-server`) over Tailscale
 * (`100.x.y.z:7842`) or home Wi-Fi. Zero cloud, 30-day Bearer token.
 */
class DowseApiClient(
    var serverUrl: String,
    var token: String? = null
) {
    private fun baseUrl(): String = serverUrl.trim().trimEnd('/')

    suspend fun pair(code: String): Pair<String, String> = withContext(Dispatchers.IO) {
        val conn = URL("${baseUrl()}/api/pair").openConnection() as HttpURLConnection
        conn.requestMethod = "POST"
        conn.setRequestProperty("Content-Type", "application/json")
        conn.doOutput = true
        val body = JSONObject().put("code", code.trim()).put("deviceName", "Dowse Android")
        conn.outputStream.use { it.write(body.toString().toByteArray()) }
        if (conn.responseCode != 200) throw IllegalStateException("Invalid pairing code")
        val json = JSONObject(conn.inputStream.bufferedReader().readText())
        val newToken = json.getString("token")
        val host = json.optString("host", "Mac")
        token = newToken
        Pair(newToken, host)
    }

    suspend fun search(query: String): Pair<List<SearchHit>, Int> = withContext(Dispatchers.IO) {
        val q = URLEncoder.encode(query, "UTF-8")
        val conn = URL("${baseUrl()}/api/search?q=$q&limit=25").openConnection() as HttpURLConnection
        conn.setRequestProperty("Authorization", "Bearer ${token.orEmpty()}")
        val json = JSONObject(conn.inputStream.bufferedReader().readText())
        val latency = json.optDouble("latencyMs", 0.0).toInt()
        val arr = json.optJSONArray("results")
        val hits = mutableListOf<SearchHit>()
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val obj = arr.getJSONObject(i)
                hits.add(
                    SearchHit(
                        fileID = obj.optString("fileID"),
                        fileName = obj.optString("fileName"),
                        path = obj.optString("path"),
                        snippet = obj.optString("snippet"),
                        pageNumber = if (obj.isNull("pageNumber")) null else obj.optInt("pageNumber")
                    )
                )
            }
        }
        Pair(hits, latency)
    }

    suspend fun ask(question: String): AskAnswer = withContext(Dispatchers.IO) {
        val conn = URL("${baseUrl()}/api/ask").openConnection() as HttpURLConnection
        conn.requestMethod = "POST"
        conn.setRequestProperty("Content-Type", "application/json")
        conn.setRequestProperty("Authorization", "Bearer ${token.orEmpty()}")
        conn.doOutput = true
        conn.outputStream.use { it.write(JSONObject().put("question", question).toString().toByteArray()) }
        val json = JSONObject(conn.inputStream.bufferedReader().readText())
        val outcome = json.optString("outcome", "abstained")
        val latency = json.optDouble("latencyMs", 0.0).toInt()
        if (outcome == "answered") {
            val sentences = json.optJSONArray("sentences")
            val text = buildString {
                if (sentences != null) {
                    for (i in 0 until sentences.length()) {
                        val s = sentences.getJSONObject(i)
                        append(s.optString("text")).append(" ")
                    }
                }
            }.trim()
            val sourcesArr = json.optJSONArray("sources")
            val sources = mutableListOf<String>()
            if (sourcesArr != null) {
                for (i in 0 until sourcesArr.length()) {
                    val src = sourcesArr.getJSONObject(i)
                    sources.add("[${src.optInt("index")}] ${src.optString("fileName")}")
                }
            }
            AskAnswer(outcome, text, sources, latency)
        } else {
            AskAnswer(outcome, "I couldn't find that in your Mac's files.", emptyList(), latency)
        }
    }

    fun fileDownloadUrl(fileID: String): String =
        "${baseUrl()}/api/file?id=${URLEncoder.encode(fileID, "UTF-8")}&token=${URLEncoder.encode(token.orEmpty(), "UTF-8")}"
}
