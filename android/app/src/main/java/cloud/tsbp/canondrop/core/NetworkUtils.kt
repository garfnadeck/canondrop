package cloud.tsbp.canondrop.core

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.net.Inet4Address
import java.net.NetworkInterface

data class NetworkEndpoint(
    val interfaceName: String,
    val label: String,
    val ipAddress: String,
    val isHotspot: Boolean
)

data class NetworkStatus(
    val endpoints: List<NetworkEndpoint> = emptyList(),
    val wifiIp: String? = null,
    val hotspotIp: String? = null,
    val isWifiConnected: Boolean = false,
    val isCellularConnected: Boolean = false,
    val hasInternet: Boolean = false
) {
    val preferredIp: String
        get() = hotspotIp ?: wifiIp ?: endpoints.firstOrNull()?.ipAddress ?: "192.168.43.1"
}

class NetworkMonitor(context: Context) {
    private val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val _status = MutableStateFlow(NetworkStatus())
    val status: StateFlow<NetworkStatus> = _status.asStateFlow()

    var onNetworkChanged: (() -> Unit)? = null

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            refresh()
            onNetworkChanged?.invoke()
        }

        override fun onLost(network: Network) {
            refresh()
            onNetworkChanged?.invoke()
        }

        override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
            refresh()
            onNetworkChanged?.invoke()
        }
    }

    fun start() {
        refresh()
        runCatching {
            cm.registerDefaultNetworkCallback(callback)
        }
    }

    fun stop() {
        runCatching { cm.unregisterNetworkCallback(callback) }
    }

    fun refresh() {
        val activeNetwork = cm.activeNetwork
        val caps = activeNetwork?.let { cm.getNetworkCapabilities(it) }
        val hasInternet = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
        val isWifi = hasInternet && caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        val isCellular = hasInternet && caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true

        val endpoints = queryIPv4Interfaces()
        val hotspotIp = endpoints.firstOrNull { it.isHotspot }?.ipAddress
        val wifiIp = endpoints.firstOrNull { !it.isHotspot && it.interfaceName.startsWith("wlan") }?.ipAddress
            ?: endpoints.firstOrNull { !it.isHotspot }?.ipAddress

        _status.value = NetworkStatus(
            endpoints = endpoints,
            wifiIp = wifiIp,
            hotspotIp = hotspotIp,
            isWifiConnected = isWifi,
            isCellularConnected = isCellular,
            hasInternet = hasInternet
        )
    }

    fun bestLocalIpFor(remoteIp: String?): String {
        val endpoints = queryIPv4Interfaces()
        if (!remoteIp.isNullOrBlank()) {
            val prefix = remoteIp.split(".").take(3).joinToString(".")
            endpoints.firstOrNull {
                it.ipAddress.split(".").take(3).joinToString(".") == prefix
            }?.let { return it.ipAddress }
        }
        return endpoints.firstOrNull { it.isHotspot }?.ipAddress
            ?: endpoints.firstOrNull { it.interfaceName.startsWith("wlan") }?.ipAddress
            ?: endpoints.firstOrNull()?.ipAddress
            ?: "192.168.43.1"
    }

    companion object {
        fun queryIPv4Interfaces(): List<NetworkEndpoint> {
            val result = mutableListOf<NetworkEndpoint>()
            runCatching {
                val interfaces = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
                while (interfaces.hasMoreElements()) {
                    val nif = interfaces.nextElement()
                    if (!nif.isUp || nif.isLoopback) continue
                    val name = nif.name.lowercase()
                    if (name.startsWith("rmnet") || name.startsWith("ccmni") || name.startsWith("tun")) continue

                    val addrs = nif.inetAddresses
                    while (addrs.hasMoreElements()) {
                        val addr = addrs.nextElement()
                        if (addr is Inet4Address && !addr.isLoopbackAddress) {
                            val ip = addr.hostAddress ?: continue
                            if (ip.startsWith("169.254.")) continue
                            val isHotspot = name.startsWith("swlan") || name.startsWith("ap") ||
                                ip.startsWith("192.168.43.") || ip.startsWith("192.168.137.")
                            val label = when {
                                isHotspot -> "Roteador Wi-Fi (Hotspot)"
                                name.startsWith("wlan") -> "Wi-Fi Local"
                                name.startsWith("eth") -> "Ethernet / USB"
                                else -> "Rede ($name)"
                            }
                            result.add(NetworkEndpoint(name, label, ip, isHotspot))
                        }
                    }
                }
            }
            return result.sortedWith(
                compareByDescending<NetworkEndpoint> { it.isHotspot }
                    .thenByDescending { it.interfaceName.startsWith("wlan") }
                    .thenBy { it.interfaceName }
            )
        }
    }
}
