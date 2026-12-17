import DaybreakCore
import Foundation
import llama

/// One encoder per semantic index. Never opens an inbox, downloads a model, or uses a provider.
package final class MiniLM: SearchEncoder {
    package static let fileName = "all-MiniLM-L6-v2-Q8_0.gguf"
    package let dimensions = 384
    package let modelID = MiniLM.digest
    static let digest = "263215c3cadd6e16740741a7624ab4cbb6c8e777688bd5331ecfbf5681c2f8ed"
    private static let capacity = 256
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let batch: OpaquePointer

    package init?(file: URL) {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
            data.sha256Hex == modelID
        else { return nil }
        _ = LlamaRuntime.start
        // The encoder is small. Keep the GPU free for foreground work and d3.
        var params = llama_model_default_params()
        params.n_gpu_layers = 0
        guard let model = llama_model_load_from_file(file.path, params) else { return nil }
        self.model = model
        var options = llama_context_default_params()
        options.n_ctx = UInt32(Self.capacity)
        options.n_batch = options.n_ctx
        options.n_ubatch = options.n_ctx
        options.n_threads = 2
        options.n_threads_batch = 2
        options.embeddings = true
        options.pooling_type = LLAMA_POOLING_TYPE_MEAN
        options.op_offload = false
        options.offload_kqv = false
        guard llama_model_n_embd_out(model) == 384, let vocab = llama_model_get_vocab(model),
            let context = llama_init_from_model(model, options)
        else {
            llama_model_free(model)
            return nil
        }
        self.vocab = vocab
        self.context = context
        guard let batch = llama_batch_ext_init(context) else {
            llama_free(context)
            llama_model_free(model)
            return nil
        }
        self.batch = batch
    }

    deinit {
        llama_batch_ext_free(batch)
        llama_free(context)
        llama_model_free(model)
    }

    package func vector(for text: String) -> [Float]? {
        guard !text.isEmpty, text.utf8.count <= 4096 else { return nil }
        var tokens = [llama_token](repeating: 0, count: text.utf8.count + 2)
        let capacity = Int32(tokens.count)
        let count = llama_tokenize(vocab, text, Int32(text.utf8.count), &tokens, capacity, true, false)
        guard count > 2 else { return nil }
        // Keep the closing separator even for unusually dense input.
        let length = min(Int(count), Self.capacity)
        tokens[length - 1] = tokens[Int(count) - 1]
        llama_batch_ext_clear(batch)
        for offset in 0..<length {
            var pos = Int32(offset)
            let index = llama_batch_ext_add_token(batch, 0, tokens[offset])
            guard index >= 0, llama_batch_ext_set_pos(batch, index, &pos),
                llama_batch_ext_set_output_embd(batch, index, true)
            else { return nil }
        }
        guard llama_process(context, LLAMA_PROCESS_TYPE_ENCODE, batch) == 0,
            let values = llama_get_embeddings_seq(context, 0)
        else { return nil }
        return Array(UnsafeBufferPointer(start: values, count: 384))
    }
}
