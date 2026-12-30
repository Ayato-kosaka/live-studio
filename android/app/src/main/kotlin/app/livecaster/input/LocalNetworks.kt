package app.livecaster.input

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.InetAddresses
import android.net.NetworkCapabilities
import android.os.Build
import androidx.core.content.ContextCompat
import app.livecaster.core.net.LocalAddress
import app.livecaster.core.net.LocalNetwork
import java.io.IOException
import java.net.NetworkInterface
import java.net.Socket
import java.net.SocketException

/** 外部カメラ（F-17）とリモコン（F-19）が使う、同じ回線のこと。 */
interface LocalNetworks {
    /** 同じ回線の機器とやり取りしてよいか。Android 17 からは、利用者の許可が要る。 */
    fun allowed(): Boolean

    /** Wi-Fi・有線・テザリングで持っているアドレス。 */
    fun addresses(): List<LocalAddress>

    /** [host] と同じ回線から出る口。携帯回線が既定になっていても、Wi-Fi の相手に届く。 */
    fun newSocket(host: String): Socket = Socket()

    companion object {
        /** 許可を尋ねるもの。要らない OS では null。 */
        val permission: String?
            get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.CINNAMON_BUN) Manifest.permission.ACCESS_LOCAL_NETWORK else null
    }
}

class AndroidLocalNetworks(private val context: Context) : LocalNetworks {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)

    override fun allowed(): Boolean {
        val permission = LocalNetworks.permission ?: return true
        return ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
    }

    override fun addresses(): List<LocalAddress> {
        val outside = outside()
        return try {
            NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
                .filter { it.isUp && !it.isLoopback && !it.isPointToPoint && it.name !in outside && !it.name.startsWith(CLAT) }
                .flatMap { it.interfaceAddresses }
                .mapNotNull { one -> one.address?.let { LocalAddress(it, one.networkPrefixLength.toInt()) } }
        } catch (_: SocketException) {
            emptyList()
        }
    }

    @Suppress("DEPRECATION")
    override fun newSocket(host: String): Socket {
        val target = try {
            InetAddresses.parseNumericAddress(host)
        } catch (_: IllegalArgumentException) {
            return Socket()
        }
        val near = connectivity.allNetworks.firstOrNull { network ->
            val links = connectivity.getLinkProperties(network)?.linkAddresses.orEmpty()
            val vpn = connectivity.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) != false
            !vpn && !target.isLoopbackAddress && LocalNetwork.reaches(target, links.map { LocalAddress(it.address, it.prefixLength) })
        }
        return try {
            near?.socketFactory?.createSocket() ?: Socket()
        } catch (_: IOException) {
            // 切れた直後。ふつうの口で試し、だめならつなぎ直す。
            Socket()
        }
    }

    /** 携帯回線と VPN の口。テザリングの口は [ConnectivityManager] に出ないので、含めたいものではなく外すものを数える。 */
    @Suppress("DEPRECATION")
    private fun outside(): Set<String> = connectivity.allNetworks.mapNotNull { network ->
        val capabilities = connectivity.getNetworkCapabilities(network) ?: return@mapNotNull null
        val far = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) || capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        if (far) connectivity.getLinkProperties(network)?.interfaceName else null
    }.toSet()

    private companion object {
        /** IPv6 だけの携帯回線が、IPv4 のために重ねる口。 */
        const val CLAT = "v4-"
    }
}
