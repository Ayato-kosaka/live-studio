package app.livecaster.core

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** 途中で落ちても前の内容が残るように、別のファイルに書き切ってから置き換える。書き込みの順番は呼ぶ側が守る。 */
internal object AtomicTextFile {
    @Throws(IOException::class)
    fun write(target: File, text: String) {
        val directory = target.absoluteFile.parentFile
        Files.createDirectories(directory.toPath())
        val temporary = File(directory, "${target.name}.tmp")
        try {
            FileOutputStream(temporary).use {
                it.write(text.encodeToByteArray())
                // 置き換えの方だけが先にディスクへ届いて、中身が空になるのを防ぐ。
                it.fd.sync()
            }
            Files.move(
                temporary.toPath(),
                target.toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        } catch (e: IOException) {
            temporary.delete()
            throw e
        }
    }
}
