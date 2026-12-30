package app.livecaster.core.net

import java.net.Inet4Address
import java.net.InetAddress

/** この端末が同じ回線（Wi-Fi・有線・テザリング）で持つアドレス。携帯回線と VPN のものは入れない。 */
data class LocalAddress(val address: InetAddress, val prefixLength: Int)

/** 外部カメラ（F-17）とリモコン（F-19）の待ち受けは、同じ回線の中の機器だけを相手にする。 */
object LocalNetwork {
    /** [remote] が、[locals] のどれかと同じ回線にいるか。端末自身（ループバック）は通す。 */
    fun reaches(remote: InetAddress, locals: List<LocalAddress>): Boolean =
        remote.isLoopbackAddress || locals.any { samePrefix(remote.address, it.address.address, it.prefixLength) }

    /** 相手の機器に打ち込んでもらうアドレス。短く、どの機器でも通る IPv4 だけを出す。 */
    fun advertised(locals: List<LocalAddress>): String? =
        locals.map { it.address }.firstOrNull { it is Inet4Address && !it.isLoopbackAddress && !it.isLinkLocalAddress }?.hostAddress

    private fun samePrefix(a: ByteArray, b: ByteArray, bits: Int): Boolean {
        // 0 は「どこでも同じ回線」になる。読めなかった値とみなして通さない。
        if (a.size != b.size || bits !in 1..a.size * 8) return false
        for (i in 0 until bits) {
            val mask = 0x80 ushr (i % 8)
            if ((a[i / 8].toInt() xor b[i / 8].toInt()) and mask != 0) return false
        }
        return true
    }
}
