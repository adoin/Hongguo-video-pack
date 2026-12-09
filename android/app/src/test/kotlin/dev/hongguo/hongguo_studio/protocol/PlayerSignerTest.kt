// SPDX-License-Identifier: GPL-3.0-only
// Published synthetic protocol vectors, from hongguoTV-livingroom 52901f74586a.
package dev.hongguo.hongguo_studio.protocol

import org.junit.Assert.*
import org.junit.Test

/** Independent fqapp vectors published by N3urda/hongguoTV 7444bb01 and hongguo-drama v7.1. */
class PlayerSignerTest {
    @Test fun runtimeRequestsKeepSignedBytesAndRejectOtherDestinations() {
        val device=mapOf("device_id" to "1000000000000001","iid" to "2000000000000001")
        val now=System.currentTimeMillis()
        val query=Signer.encode(device+mapOf("aid" to "8662","ts" to (now/1000).toString(),"_rticket" to now.toString()))
        val url="https://is.snssdk.com/service/settings/v3/?$query"
        val body=byteArrayOf(0)
        val signed=PlayerSigner.runtimeRequest(url,body,device)
        assertEquals(url,signed.url)
        assertArrayEquals(body,signed.body)
        assertEquals(digest("MD5",body).hex(),signed.headers["x-ss-stub"])
        assertThrows(IllegalArgumentException::class.java) { PlayerSigner.runtimeRequest(url.replace("is.snssdk.com","untrusted.test"),body,device) }
        assertThrows(IllegalArgumentException::class.java) { PlayerSigner.runtimeRequest(url.replace("https:","http:"),body,device) }
        assertThrows(IllegalArgumentException::class.java) { PlayerSigner.runtimeRequest(url,body,device+mapOf("iid" to "2000000000000002")) }
    }
    @Test fun originalPostAndFallbackUseTheSameSignerAndBindTheirActualBodies() {
        val device=VendorConstants.device+mapOf("device_id" to "1000000000000001","iid" to "2000000000000001")
        val body="""{"mixed_video_id_map":{"1004":["123"]}}""".toByteArray()
        val primary=PlayerSigner.request("123",device,body)
        val fallback=PlayerSigner.request("123",device)
        assertEquals("/novel/player/multi_video_model/v1/",java.net.URI(primary.url).path)
        assertEquals(digest("MD5",body).hex(),primary.headers["x-ss-stub"])
        assertArrayEquals(body,primary.body)
        assertNull(primary.headers["x-medusa"])
        assertEquals("/reading/bookapi/video_tab/multi_video_model/v1/",java.net.URI(fallback.url).path)
        assertNull(fallback.body)
    }
    @Test fun argusMatchesExternal551Ciphertext() {
        val query = "aid=1967&device_id=X&iid=333"
        assertEquals("8oEOCRTb0LQf+M+MsliYu4M9kBzAlzXvFgL/Ub198hyoBGxYfNXLAENmH+K/10JQ+Rbhm2zRxNtNv5wVd885xcb6C6F10zp/9jVeGHGz8plz8W3UXHHNrFKjJptjQElGDbyaVLSKt56+HfwO7ENYMfjVv/5PNi1upVciiHqyOPDDAtwi/fZkwBoU1kC7RolMOuedn4lCg/s0CjnNvxFT0QpF/K0yoW3Zpu30tkadIET7WbZ3+7KT3c1yAA6RKWI4mmw=",
            Argus.sign(query, "", 1234567890, 1967, PlayerSigner.LICENSE_ID, "X", "", 554000487))
    }

    @Test fun ladonMatchesExternalFixedRandomVector() {
        assertEquals("AQIDBKM7Y7bWnOIUXmTybD6/MpGbuge4sBwUJsyHVivhtMsH",
            Ladon.encrypt(1700000000, PlayerSigner.LICENSE_ID, 1967, hex("01020304")))
        assertEquals("08ffffffff0f1005", ProtoBuf().putVarint(1, -1).putVarint(2, 4294967301).toBuf().hex())
    }

    @Test fun hashesBindFinalQueryAndActualCompressedBody() {
        assertEquals("106e34a2b8c7", Argus.bodyHash("").hex())
        val body=hex("1f8b0800000000000003")
        val headers=PlayerSigner.headers("aid=8662&device_id=333&iid=444",body,1700000000)
        assertEquals(digest("MD5",body).hex(),headers["x-ss-stub"])
        assertEquals("1700000000000",headers["x-ss-req-ticket"])
        assertFalse(Argus.queryHash("x=%20").contentEquals(Argus.queryHash("x=+")))
    }
}
