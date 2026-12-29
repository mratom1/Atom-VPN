package asia.mratom.atomvpn

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.Config
import java.io.BufferedReader
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStreamReader
import kotlin.concurrent.thread

/**
 * Atom VPN — a minimal, real WireGuard client built on the official
 * WireGuard tunnel library (GoBackend userspace implementation).
 *
 * The user imports a .conf produced by server/add-client.sh (file or paste).
 * The config is stored only in app-private storage; nothing is uploaded.
 */
class MainActivity : AppCompatActivity() {

    private class AtomTunnel : Tunnel {
        override fun getName(): String = "atom-vpn"
        override fun onStateChange(newState: Tunnel.State) {
            // State is also returned by Backend.setState; UI polls statistics.
        }
    }

    private val backend by lazy { GoBackend(applicationContext) }
    private val tunnel = AtomTunnel()
    private val handler = Handler(Looper.getMainLooper())

    private lateinit var statusText: TextView
    private lateinit var statsText: TextView
    private lateinit var configText: TextView
    private lateinit var connectButton: Button

    @Volatile private var connected = false
    @Volatile private var busy = false

    private val configFile: File get() = File(filesDir, "atom-vpn.conf")

    private val vpnPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            if (result.resultCode == Activity.RESULT_OK) {
                startTunnel()
            } else {
                toast("VPN permission denied — Atom VPN cannot connect.")
            }
        }

    private val importLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri == null) return@registerForActivityResult
            try {
                val text = contentResolver.openInputStream(uri)?.bufferedReader()?.readText()
                    ?: throw IllegalStateException("Could not read the selected file.")
                saveConfig(text)
            } catch (e: Exception) {
                toast("Import failed: ${e.message}")
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        statusText = findViewById(R.id.statusText)
        statsText = findViewById(R.id.statsText)
        configText = findViewById(R.id.configText)
        connectButton = findViewById(R.id.connectButton)

        connectButton.setOnClickListener {
            if (busy) return@setOnClickListener
            if (connected) stopTunnel() else requestConnect()
        }
        findViewById<Button>(R.id.importButton).setOnClickListener {
            importLauncher.launch(arrayOf("*/*"))
        }
        findViewById<Button>(R.id.pasteButton).setOnClickListener { showPasteDialog() }

        refreshConfigSummary()
        handler.post(statsRunnable)
    }

    override fun onDestroy() {
        handler.removeCallbacks(statsRunnable)
        super.onDestroy()
    }

    // --- Configuration -------------------------------------------------------

    private fun parseConfig(text: String): Config =
        Config.parse(BufferedReader(InputStreamReader(ByteArrayInputStream(text.toByteArray()))))

    private fun saveConfig(text: String) {
        // Validate first so a broken config is never stored.
        val config = parseConfig(text)
        configFile.writeText(text)
        toast("Configuration imported.")
        refreshConfigSummary(config)
    }

    private fun refreshConfigSummary(parsed: Config? = null) {
        if (!configFile.exists()) {
            configText.text = "No configuration imported yet.\n" +
                "On your VPS run: sudo bash add-client.sh phone\n" +
                "then import or paste the .conf it prints."
            return
        }
        try {
            val config = parsed ?: parseConfig(configFile.readText())
            val peer = config.peers.firstOrNull()
            val endpoint = peer?.endpoint?.map { it.toString() }?.orElse("not set") ?: "not set"
            val allowed = peer?.allowedIps?.joinToString(", ") { it.toString() } ?: "not set"
            val dns = config.`interface`.dnsServers.joinToString(", ") { it.hostAddress ?: it.toString() }
            configText.text = "Server endpoint: $endpoint\n" +
                "Allowed IPs: $allowed\n" +
                "DNS: ${if (dns.isEmpty()) "not set" else dns}"
        } catch (e: Exception) {
            configText.text = "Stored configuration is invalid: ${e.message}"
        }
    }

    private fun showPasteDialog() {
        val input = EditText(this).apply {
            hint = "[Interface]\nPrivateKey = ...\n[Peer]\n..."
            minLines = 8
        }
        AlertDialog.Builder(this)
            .setTitle("Paste WireGuard configuration")
            .setView(input)
            .setPositiveButton("Save") { _, _ ->
                try {
                    saveConfig(input.text.toString())
                } catch (e: Exception) {
                    toast("Invalid configuration: ${e.message}")
                }
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    // --- Tunnel control --------------------------------------------------------

    private fun requestConnect() {
        if (!configFile.exists()) {
            toast("Import a configuration first.")
            return
        }
        val prepareIntent = VpnService.prepare(this)
        if (prepareIntent != null) {
            vpnPermissionLauncher.launch(prepareIntent)
        } else {
            startTunnel()
        }
    }

    private fun startTunnel() {
        val config = try {
            parseConfig(configFile.readText())
        } catch (e: Exception) {
            toast("Invalid configuration: ${e.message}")
            return
        }
        busy = true
        setStatus("Connecting…")
        thread {
            try {
                val state = backend.setState(tunnel, Tunnel.State.UP, config)
                connected = state == Tunnel.State.UP
                runOnUiThread {
                    setStatus(if (connected) "Connected" else "Disconnected")
                    connectButton.text = if (connected) "Disconnect" else "Connect"
                }
            } catch (e: Exception) {
                connected = false
                runOnUiThread {
                    setStatus("Disconnected")
                    toast("Connect failed: ${e.message}")
                }
            } finally {
                busy = false
            }
        }
    }

    private fun stopTunnel() {
        busy = true
        setStatus("Disconnecting…")
        thread {
            try {
                backend.setState(tunnel, Tunnel.State.DOWN, null)
            } catch (e: Exception) {
                runOnUiThread { toast("Disconnect failed: ${e.message}") }
            } finally {
                connected = false
                busy = false
                runOnUiThread {
                    setStatus("Disconnected")
                    connectButton.text = "Connect"
                    statsText.text = ""
                }
            }
        }
    }

    // --- Status / statistics ---------------------------------------------------

    private val statsRunnable = object : Runnable {
        override fun run() {
            if (connected) {
                thread {
                    try {
                        val stats = backend.getStatistics(tunnel)
                        val rx = formatBytes(stats.totalRx())
                        val tx = formatBytes(stats.totalTx())
                        runOnUiThread { statsText.text = "Downloaded: $rx   Uploaded: $tx" }
                    } catch (_: Exception) {
                        // Statistics are best-effort; ignore transient errors.
                    }
                }
            }
            handler.postDelayed(this, 2000)
        }
    }

    private fun setStatus(text: String) {
        statusText.text = text
    }

    private fun formatBytes(bytes: Long): String = when {
        bytes < 1024 -> "$bytes B"
        bytes < 1024 * 1024 -> "%.1f KB".format(bytes / 1024.0)
        bytes < 1024 * 1024 * 1024 -> "%.1f MB".format(bytes / (1024.0 * 1024))
        else -> "%.2f GB".format(bytes / (1024.0 * 1024 * 1024))
    }

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_LONG).show()
    }
}
