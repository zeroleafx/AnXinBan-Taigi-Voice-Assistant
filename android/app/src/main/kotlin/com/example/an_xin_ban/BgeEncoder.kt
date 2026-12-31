package com.example.an_xin_ban

import android.content.Context
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.Environment
import com.google.ai.edge.litert.TensorBuffer
import java.io.File

/** The small, packaged guide encoder; no network or persistent inference state. */
internal class BgeEncoder(private val context: Context) {
  fun embed(ids: IntArray, mask: IntArray): List<Double> {
    val file = File(context.cacheDir, "bge-c5fe04dc.tflite")
    if (file.length() != 26469440L) {
      val temporary = File(context.cacheDir, "bge-c5fe04dc.tmp")
      try {
        context.assets.open("bge/model.tflite").use { source ->
          temporary.outputStream().use { source.copyTo(it) }
        }
        check(temporary.length() == 26469440L)
        check(temporary.renameTo(file))
      } finally {
        temporary.delete()
      }
    }
    val env = Environment.create()
    try {
      val options = CompiledModel.Options(Accelerator.CPU)
      options.cpuOptions = CompiledModel.CpuOptions(numThreads = 2)
      val compiled = CompiledModel.create(file.path, options, env)
      val buffers = mutableListOf<TensorBuffer>()
      try {
        val signature = "serving_default"
        val inputs = listOf("args_0", "args_1").associateWith {
          compiled.createInputBuffer(it, signature).also { buffer -> buffers.add(buffer) }
        }
        val outputs = listOf("last_hidden_state", "pooler_output").associateWith {
          compiled.createOutputBuffer(it, signature).also { buffer -> buffers.add(buffer) }
        }
        inputs.getValue("args_0").writeInt(ids)
        inputs.getValue("args_1").writeInt(mask)
        compiled.run(inputs, outputs, signature)
        // BGE uses CLS from last_hidden_state, not BERT's pooler projection.
        return outputs.getValue("last_hidden_state").readFloat().take(512).map { it.toDouble() }
      } finally {
        buffers.forEach { it.close() }
        compiled.close()
      }
    } finally {
      env.close()
    }
  }
}
