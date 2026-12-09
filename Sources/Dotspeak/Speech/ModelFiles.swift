import Foundation

/// The files of each model that can be fetched: where each is, how big, and what its SHA-256 must be.
/// Written from what was downloaded and checked when the model was added: a file that differs is not used.
extension Engine {
    /// Releases of ysrdevs/dotspeak-models hold the files of the models converted for Dotspeak, one release to
    /// a model, named as its folder is. They are asked when the first place does not answer.
    static let mirror = "https://github.com/ysrdevs/dotspeak-models/releases/download/"

    /// FluidInference's Core ML conversion of NVIDIA's Parakeet TDT 0.6B v3, at one fixed revision.
    static let parakeetSource = "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe/"
    static let parakeetFiles: [ModelFile] = [
        ModelFile("Decoder.mlmodelc/analytics/coremldata.bin", 243, "4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350"),
        ModelFile("Decoder.mlmodelc/coremldata.bin", 554, "18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99"),
        ModelFile("Decoder.mlmodelc/metadata.json", 3427, "a39e93cd8371b8ded92635c7804fcd0590f0d1dd9415c6d19a0484be073077d9"),
        ModelFile("Decoder.mlmodelc/model.mil", 13110, "ef2a0a281695398a62fde86ac269c68f73d5b578d7ed3b31f2ba91a2d1ea1f35"),
        ModelFile("Decoder.mlmodelc/weights/weight.bin", 23604992, "48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41"),
        ModelFile("Encoder_v2.mlmodelc/analytics/coremldata.bin", 243, "af98d71151609799efbbffc00112fcba4bd91adf0b01135a982c574e91822f9c"),
        ModelFile("Encoder_v2.mlmodelc/coremldata.bin", 478, "70628bd4fd25fb554cc0cebc31356723930c885480132bf3ecd1b5dbe71dd0a2"),
        ModelFile("Encoder_v2.mlmodelc/model.mil", 1002653, "abc621390840dd064e6833dc098101706621e47e17119ead904f8c383211dd1d"),
        ModelFile("Encoder_v2.mlmodelc/weights/weight.bin", 594211328, "8d2c79e15a4545e08fe3a21fe741e42b8bf24329db81de8fdfacd92388ea5a66"),
        ModelFile("JointDecisionv3.mlmodelc/analytics/coremldata.bin", 243, "26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c"),
        ModelFile("JointDecisionv3.mlmodelc/coremldata.bin", 521, "f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342"),
        ModelFile("JointDecisionv3.mlmodelc/metadata.json", 3453, "d9307211b9a37e0f0ac260c7660b1571a3de25841035cfdf9b58fd40425f890f"),
        ModelFile("JointDecisionv3.mlmodelc/model.mil", 11775, "be60732943389a047175111a83f8839f3eb39d4803adafa828a0871b2f39818d"),
        ModelFile("JointDecisionv3.mlmodelc/weights/weight.bin", 12642764, "4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e"),
        ModelFile("Preprocessor.mlmodelc/analytics/coremldata.bin", 243, "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
        ModelFile("Preprocessor.mlmodelc/coremldata.bin", 486, "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
        ModelFile("Preprocessor.mlmodelc/metadata.json", 2841, "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
        ModelFile("Preprocessor.mlmodelc/model.mil", 28181, "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
        ModelFile("Preprocessor.mlmodelc/weights/weight.bin", 491072, "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
        ModelFile("parakeet_vocab.json", 151122, "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
    ]
}

extension Engine {
    /// Cohere's Transcribe 2 Nano (revision 5c711e69 of CohereLabs/cohere-transcribe-2.0-nano), converted to
    /// Core ML for Dotspeak with the scripts in Scripts/convert: the 8-bit reader and writer.
    static let nanoSource: String? = "https://huggingface.co/ysrdevs/cohere-transcribe-2.0-nano-coreml/resolve/1fd6a1f3235df227c37e5008fa5401059e04c45a/"
    static let nanoFiles: [ModelFile] = [
        ModelFile("Frontend.mlmodelc/analytics/coremldata.bin", 243, "0bcf4698a0ff555b8c33567e9eeaea76cb0fd2ba01dc6201685f60b32db3d681"),
        ModelFile("Frontend.mlmodelc/coremldata.bin", 565, "b04525734d7859fb06db7af31e90dd4ad40faa8f06b338bcfeb5e74bb2b40bfd"),
        ModelFile("Frontend.mlmodelc/model.mil", 10988, "b39294674cc055ba50263ab5a947960aab947cba20aeb08da2304dcb1072dcaf"),
        ModelFile("Frontend.mlmodelc/weights/weight.bin", 3438580, "03ec069d626c7eb4acf5bcfd65d46bd3efb0ee018552993fd97ead44b06f8409"),
        ModelFile("Encoder8.mlmodelc/analytics/coremldata.bin", 243, "3c9267707594c62465b06105a65ff93ad82b34818e77a53eef50d444b461ffb0"),
        ModelFile("Encoder8.mlmodelc/coremldata.bin", 596, "58f515776e7377dfe9fcaa70957edd57814b948299f627f40a637cadb6813b25"),
        ModelFile("Encoder8.mlmodelc/model.mil", 1062315, "e6526c7b0456f3cce107dc11b2ef463274b92622b8c193799e17dc29d5be976d"),
        ModelFile("Encoder8.mlmodelc/weights/weight.bin", 367706496, "4af6e21965d2757f68430b0082403c8af7551dbf461c6412392a4315850198de"),
        ModelFile("Decoder8.mlmodelc/analytics/coremldata.bin", 243, "757d8160e423b8836c0fe06f92a321f046837baa0ce5a0ef76131f908e3c3e24"),
        ModelFile("Decoder8.mlmodelc/coremldata.bin", 873, "7620f6a0f99001d41c56b2d898a051189f096bc04ec62f5023da332bc76483ee"),
        ModelFile("Decoder8.mlmodelc/model.mil", 167546, "fc57a76d7d90388fca634983b1a1d0c0b521c96ac03ec670a71a211c0fe7ac86"),
        ModelFile("Decoder8.mlmodelc/weights/weight.bin", 75842368, "2c8b34f2915fe46a5209b54c4868eb9847f022d46267cf81148e9672dec83c8b"),
        ModelFile("vocab.json", 169401, "09485bf3f184e2905d0afc993c2b10bad2b746a201ba3e1fefa2c89306f11032"),
    ]
}

extension Engine {
    /// Cohere's Transcribe 2 (revision 48365bd7 of CohereLabs/cohere-transcribe-2.0), converted to Core ML for
    /// Dotspeak with the scripts in Scripts/convert: the 8-bit reader and writer.
    static let transcribeSource: String? = "https://huggingface.co/ysrdevs/cohere-transcribe-2.0-coreml/resolve/ef660a6950c2896adcb8f6069667ef8084e01351/"
    static let transcribeFiles: [ModelFile] = [
        ModelFile("Frontend.mlmodelc/analytics/coremldata.bin", 243, "da1caf1999cd6b3ff00d2ce4975c433bc3485580201a2c5d1ab26cafb0f24039"),
        ModelFile("Frontend.mlmodelc/coremldata.bin", 560, "1f596d4f2c44d97e821d6989b40e7e84e8b90608d48933cc456a1213a1b7d35a"),
        ModelFile("Frontend.mlmodelc/model.mil", 10988, "b39294674cc055ba50263ab5a947960aab947cba20aeb08da2304dcb1072dcaf"),
        ModelFile("Frontend.mlmodelc/weights/weight.bin", 3438580, "03ec069d626c7eb4acf5bcfd65d46bd3efb0ee018552993fd97ead44b06f8409"),
        ModelFile("Encoder8.mlmodelc/analytics/coremldata.bin", 243, "4da3237c9bdf47bbca790021404bd99066c7939b9a2c9e34506403b58eaee049"),
        ModelFile("Encoder8.mlmodelc/coremldata.bin", 591, "9112cda57ad5acfd76c6dc9532d24d2356d71ad163099c62c928ebe5ad2541ca"),
        ModelFile("Encoder8.mlmodelc/model.mil", 2125560, "0bd8c34f5be0a6cd82bc18b9d995ef31d852f83f7e3a40e10e9c3dbe836e826f"),
        ModelFile("Encoder8.mlmodelc/weights/weight.bin", 1993578880, "90fc8703fea5c0f86278795e0585be7c6f6a1f829b6fa605262c6cdc67ce6645"),
        ModelFile("Decoder8.mlmodelc/analytics/coremldata.bin", 243, "80a2eb21a75c9a3801bcda97e5c619c12e4aa5eb131929624b574bd7e4279d49"),
        ModelFile("Decoder8.mlmodelc/coremldata.bin", 1100, "98d4c69896e24d1369c8ae2605903b20048dc3d63476990f38e89e33686f754e"),
        ModelFile("Decoder8.mlmodelc/model.mil", 320494, "3b46d1d9df140eba2bd935c92d2db811105dfa6b8b5ad075ecc7a815b4d968eb"),
        ModelFile("Decoder8.mlmodelc/weights/weight.bin", 134694720, "446fa29b20eaed08e58245ddae093dc958de82d1979c89dcddde1825c0f817f4"),
        ModelFile("vocab.json", 169401, "09485bf3f184e2905d0afc993c2b10bad2b746a201ba3e1fefa2c89306f11032"),
    ]
}

/// What times the words of the two Transcribe models: the part of Transcribe 2 Nano that hears where each
/// piece of a word is said, converted with Scripts/convert, and the tables it reads by. The two models hear
/// sound the same way and spell alike, so the one set of files times the words of both. It is not needed to
/// write, and so is fetched apart from them and only when asked for.
enum WordFiles {
    /// The folder they are kept in, beside the models' own.
    static let folderName = "transcribe2-words"
    /// Where they are fetched from: the Nano model's repository, at the revision they were added in. Nil when
    /// there is nowhere.
    static let source: String? = "https://huggingface.co/ysrdevs/cohere-transcribe-2.0-nano-coreml/resolve/2d0db9d13823c480db586af5573563d920684fb7/"
    /// The folder of the model they are published with.
    static let publishedWith = "transcribe2-nano"
    static let files: [ModelFile] = [
        ModelFile("Timing8.mlmodelc/analytics/coremldata.bin", 243, "10bc6dd7028e41dca1b3e91dfaa54c8b106a0de7f8369b7b1796c54451efcd13"),
        ModelFile("Timing8.mlmodelc/coremldata.bin", 571, "d3893fc25d04ee01c0bb33d6a129d9f1f72f841df7c41d2c624b08e3d2a26276"),
        ModelFile("Timing8.mlmodelc/model.mil", 400701, "ef212f04eaf23d5a4e32fdc4a242a4782a0e67df4e0bebe87333e7affef029cf"),
        ModelFile("Timing8.mlmodelc/weights/weight.bin", 159603456, "1ba4a61c370257fdba79f5e00853b223343fc2cba8dd3eedbd1835212c146c57"),
        ModelFile("timing.json", 892755, "aaf133a49fe8c2c3ad399c2231cfd27c41fc87415b041914f01ba8ffdf4f73b5"),
    ]

    static var bytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// "160 MB"
    static var size: String { Words.megabytes(bytes) }

    /// The places in the order they are tried, with the same debug switches as the models have.
    static var sources: [ModelSource] {
        if let override = App.environment["DOTSPEAK_MODEL_SOURCE"] {
            let first = URL(string: override + publishedWith + "/").map { [ModelSource($0)] } ?? []
            let second = App.environment["DOTSPEAK_MODEL_MIRROR"].flatMap { URL(string: $0 + publishedWith + "/") }.map { [ModelSource($0, flat: true)] } ?? []
            return first + second
        }
        guard let first = source.flatMap({ URL(string: $0) }) else { return [] }
        return [ModelSource(first)] + (URL(string: Engine.mirror + publishedWith + "/").map { [ModelSource($0, flat: true)] } ?? [])
    }
}

/// Spokenly's Cleanup 1, a small language model that tidies dictated text, in the Core ML form Spokenly
/// publishes, at one fixed revision. It is no part of writing down what was said, and is fetched only when
/// asked for.
enum CleanupFiles {
    static let title = "Spokenly Cleanup 1"
    static let folderName = "cleanup-1"
    static let source: String? = "https://huggingface.co/spokenly/cleanup-1-coreml/resolve/19212532215b2b64ca86c14b6b61129a4ab72a50/"
    static let files: [ModelFile] = [
        ModelFile("CleanupNeuralEngine.mlmodelc/analytics/coremldata.bin", 243, "f8cbefb6bc0c5dd98be0def7bc051599ac59cd0432973c975cb45bfd91e1ec2a"),
        ModelFile("CleanupNeuralEngine.mlmodelc/coremldata.bin", 1818, "3a04fbc91028655233134f21b07b9270397d1e11d4260fa345e6e7e05644995d"),
        ModelFile("CleanupNeuralEngine.mlmodelc/metadata.json", 30157, "0368252c088c0b9e7c717ed4bb6f69b2193a9c103092a3ef3fed29b259df9334"),
        ModelFile("CleanupNeuralEngine.mlmodelc/model.mil", 6204964, "453d88bf77513d28188eae1041de228f1c99e8e1812dd8f3c1e074d35e859a75"),
        ModelFile("CleanupNeuralEngine.mlmodelc/weights/weight.bin", 753622016, "1f70a42c5773f4b873acf67ac887372a299cdff970abf7f15e82f62578b27b88"),
        ModelFile("LICENSE", 11358, "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
        ModelFile("NOTICE", 550, "811a6a7343ca81683afde78fb76c891d07ca224bb24816703fcd6027e483753d"),
        ModelFile("tokenizer.json", 11422650, "be75606093db2094d7cd20f3c2f385c212750648bd6ea4fb2bf507a6a4c55506"),
    ]

    /// Where it is fetched from, with the same debug switch as the models have.
    static var sources: [ModelSource] {
        if let override = App.environment["DOTSPEAK_MODEL_SOURCE"] {
            return URL(string: override + folderName + "/").map { [ModelSource($0)] } ?? []
        }
        return source.flatMap { URL(string: $0) }.map { [ModelSource($0)] } ?? []
    }
}

/// What is fetched apart from the models that write the words down, each in a folder of its own beside theirs.
enum Extra: CaseIterable {
    /// What times the words of the Transcribe models.
    case words
    /// The model that tidies what was written down.
    case cleanup

    var folderName: String { self == .words ? WordFiles.folderName : CleanupFiles.folderName }
    var files: [ModelFile] { self == .words ? WordFiles.files : CleanupFiles.files }
    var sources: [ModelSource] { self == .words ? WordFiles.sources : CleanupFiles.sources }
    var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
    /// "771 MB"
    var size: String { Words.megabytes(bytes) }
}
