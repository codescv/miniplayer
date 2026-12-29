// Pure-Swift ONNX graph executor (Foundation + Accelerate only).
//
// Load: parse the protobuf, validate every op, constant-fold nodes whose
// inputs are all constants, fuse MatMul→Softmax→MatMul attention blocks (so
// the [B,H,M,N] score tensor is never materialized), and precompute consumer
// refcounts. Run: execute nodes in topological order, releasing each
// intermediate right after its last consumer and reusing dead buffers in place
// for elementwise ops.

import Foundation

public final class OnnxModel: @unchecked Sendable {
  public let inputNames: [String]
  public let outputNames: [String]
  /// Declared input shapes (-1 for symbolic dims), keyed by input name.
  public let inputShapes: [String: [Int]]
  /// Node count of the model as stored in the file.
  public var nodeCount: Int { originalNodeCount }
  /// Op types present in the model file.
  public var opTypes: Set<String> { originalOpTypes }
  public var initializerCount: Int { originalInitializerCount }
  /// Nodes actually executed per run after constant folding and fusion.
  public var executedNodeCount: Int { nodes.count }
  /// Number of MatMul→Softmax→MatMul blocks fused at load.
  public private(set) var fusedAttentionCount = 0
  /// Number of ConvTranspose→Slice crops folded into the ConvTranspose.
  public private(set) var fusedCropCount = 0
  /// Number of erf-GELU chains / Split→Sigmoid→Mul GLUs fused at load.
  public private(set) var fusedGeluCount = 0
  public private(set) var fusedGluCount = 0
  /// Peak bytes of live engine-allocated tensors during the last run
  /// (excludes mapped weights, caller buffers and short-lived kernel scratch).
  public var lastRunPeakBytes: Int {
    statsLock.lock()
    defer { statsLock.unlock() }
    return peakBytes
  }

  public let opsetVersion: Int

  private let originalNodeCount: Int
  private let originalOpTypes: Set<String>
  private let originalInitializerCount: Int
  private let backing: NSData

  private struct Node {
    var proto: OnnxNodeProto
    var inputs: [Int]  // value ids, -1 = absent optional input
    var outputs: [Int]
  }

  private var nodes: [Node] = []
  private var valueNames: [String] = []
  private var constants: [OnnxTensor?] = []
  private var consumerCounts: [Int] = []
  private var isGraphOutput: [Bool] = []
  private var inputIds: [String: Int] = [:]
  private var outputIds: [String: Int] = [:]
  private let lock = NSLock()  // serializes runs
  private let statsLock = NSLock()  // never held across a run
  private var peakBytes = 0

  public convenience init(contentsOf url: URL) throws {
    let data: Data
    do {
      data = try Data(contentsOf: url, options: .alwaysMapped)
    } catch {
      throw OnnxError.parse("cannot read \(url.lastPathComponent): \(error.localizedDescription)")
    }
    try self.init(data: data)
  }

  public init(data: Data) throws {
    // NSData keeps a stable `bytes` pointer for its lifetime (mapped Data bridges
    // without copying), which zero-copy initializers reference.
    let ns = data as NSData
    backing = ns
    guard ns.length > 0 else { throw OnnxError.parse("empty model data") }
    let base = ns.bytes.assumingMemoryBound(to: UInt8.self)
    let model = try OnnxProtoParser.parseModel(base: base, count: ns.length, keepAlive: ns)
    opsetVersion = model.opsetVersion > 0 ? model.opsetVersion : 13
    let graph = model.graph
    originalNodeCount = graph.nodes.count
    originalOpTypes = Set(graph.nodes.map { $0.opType })
    originalInitializerCount = graph.initializers.count

    // Unsupported ops fail fast at load.
    for n in graph.nodes {
      if !(n.domain.isEmpty || n.domain == "ai.onnx") {
        throw OnnxError.unsupportedOperator(
          op: n.opType, node: n.name, detail: "domain \(n.domain)")
      }
      if !OnnxOps.supported.contains(n.opType) || n.opType.hasPrefix("__") {
        throw OnnxError.unsupportedOperator(op: n.opType, node: n.name, detail: "not implemented")
      }
    }

    let initNames = Set(graph.initializers.map { $0.0 })
    let realInputs = graph.inputs.filter { !initNames.contains($0.name) }
    inputNames = realInputs.map { $0.name }
    outputNames = graph.outputs.map { $0.name }
    var shapes: [String: [Int]] = [:]
    for i in realInputs { shapes[i.name] = i.dims }
    inputShapes = shapes

    // Value ids.
    var ids: [String: Int] = [:]
    func id(_ name: String) -> Int {
      if let i = ids[name] { return i }
      let i = valueNames.count
      ids[name] = i
      valueNames.append(name)
      return i
    }
    for name in inputNames { inputIds[name] = id(name) }
    for (name, _) in graph.initializers { _ = id(name) }
    for n in graph.nodes {
      for i in n.inputs where !i.isEmpty { _ = id(i) }
      for o in n.outputs where !o.isEmpty { _ = id(o) }
    }
    for name in outputNames { outputIds[name] = id(name) }
    constants = [OnnxTensor?](repeating: nil, count: valueNames.count)
    for (name, t) in graph.initializers where !inputNames.contains(name) {
      constants[ids[name]!] = t
    }

    // Topological validation + constant folding.
    var available = [Bool](repeating: false, count: valueNames.count)
    for (_, i) in inputIds { available[i] = true }
    for (k, c) in constants.enumerated() where c != nil { available[k] = true }
    var prepared: [Node] = []
    for n in graph.nodes {
      let ins = n.inputs.map { $0.isEmpty ? -1 : ids[$0]! }
      let outs = n.outputs.map { $0.isEmpty ? -1 : ids[$0]! }
      for (slot, i) in ins.enumerated() where i >= 0 && !available[i] {
        throw OnnxError.parse(
          "node \(n.name) (\(n.opType)) input #\(slot) '\(n.inputs[slot])' is not produced earlier (graph not topologically sorted?)"
        )
      }
      let foldable = ins.allSatisfy { $0 < 0 || constants[$0] != nil }
      if foldable {
        let inputs = ins.map { $0 < 0 ? nil : constants[$0] }
        let results = try OnnxOps.execute(
          n, inputs: inputs, reusable: inputs.map { _ in false },
          opset: opsetVersion)
        for (k, o) in outs.enumerated() where o >= 0 && k < results.count {
          constants[o] = results[k]
          available[o] = true
        }
        continue
      }
      for o in outs where o >= 0 { available[o] = true }
      prepared.append(Node(proto: n, inputs: ins, outputs: outs))
    }
    for (name, i) in outputIds where !available[i] {
      throw OnnxError.parse("graph output \(name) is never produced")
    }
    isGraphOutput = [Bool](repeating: false, count: valueNames.count)
    for (_, i) in outputIds { isGraphOutput[i] = true }
    nodes = prepared
    fuseGeluAndGlu()
    fuseAttention()
    fuseConvTransposeCrop()
    hoistShapeNodes()
    // Consumer refcounts over the final node list.
    consumerCounts = [Int](repeating: 0, count: valueNames.count)
    for n in nodes {
      for i in n.inputs where i >= 0 { consumerCounts[i] += 1 }
    }
    // Drop folded constants nobody references any more (e.g. raw qkv weights).
    for k in 0..<constants.count
    where constants[k] != nil && consumerCounts[k] == 0 && !isGraphOutput[k] {
      constants[k] = nil
    }
  }

  /// value id → indices of consuming nodes, and value id → producing node.
  private func graphIndex() -> (consumers: [[Int]], producer: [Int]) {
    var consumers = [[Int]](repeating: [], count: valueNames.count)
    var producer = [Int](repeating: -1, count: valueNames.count)
    for (k, n) in nodes.enumerated() {
      for i in n.inputs where i >= 0 { consumers[i].append(k) }
      for o in n.outputs where o >= 0 { producer[o] = k }
    }
    return (consumers, producer)
  }

  private func constantScalar(_ v: Int) -> Float? {
    guard v >= 0, let c = constants[v], c.count == 1, c.dataType == .float else { return nil }
    return c.floatPointer[0]
  }

  /// erf-GELU: Div(x,c)→Erf→Add(1)→Mul(x)→Mul(0.5) and
  /// GLU: Split(x, 2)→Sigmoid(b)→Mul(a, ·), each into one fused node.
  private func fuseGeluAndGlu() {
    let (consumers, producer) = graphIndex()
    var remove = Set<Int>()
    func single(_ v: Int) -> Int? {
      guard v >= 0, !isGraphOutput[v], consumers[v].count == 1 else { return nil }
      return consumers[v][0]
    }
    /// For a binary node with inputs {v, other}, returns `other`.
    func otherInput(_ n: Node, _ v: Int) -> Int? {
      guard n.inputs.count == 2 else { return nil }
      if n.inputs[0] == v { return n.inputs[1] }
      if n.inputs[1] == v { return n.inputs[0] }
      return nil
    }
    for (k, erf) in nodes.enumerated() where erf.proto.opType == "Erf" {
      let d = erf.inputs[0]
      guard d >= 0, single(d) == k, producer[d] >= 0 else { continue }
      let div = nodes[producer[d]]
      guard div.proto.opType == "Div", div.inputs.count == 2,
        let divisor = constantScalar(div.inputs[1]),
        divisor > 0
      else { continue }
      let x = div.inputs[0]
      guard x >= 0, constants[x] == nil,
        let addIdx = single(erf.outputs[0]), nodes[addIdx].proto.opType == "Add",
        let one = otherInput(nodes[addIdx], erf.outputs[0]), constantScalar(one) == 1,
        let mulIdx = single(nodes[addIdx].outputs[0]), nodes[mulIdx].proto.opType == "Mul",
        otherInput(nodes[mulIdx], nodes[addIdx].outputs[0]) == x,
        let mul2Idx = single(nodes[mulIdx].outputs[0]), nodes[mul2Idx].proto.opType == "Mul",
        let half = otherInput(nodes[mul2Idx], nodes[mulIdx].outputs[0]), constantScalar(half) == 0.5
      else { continue }
      var fused = OnnxNodeProto()
      fused.name = nodes[mul2Idx].proto.name + "/fused_gelu"
      fused.opType = OnnxOps.fusedGeluOp
      fused.inputs = [valueNames[x]]
      fused.outputs = nodes[mul2Idx].proto.outputs
      fused.attributes["divisor"] = .float(divisor)
      nodes[mul2Idx] = Node(proto: fused, inputs: [x], outputs: nodes[mul2Idx].outputs)
      remove.formUnion([producer[d], k, addIdx, mulIdx])
      fusedGeluCount += 1
    }
    for (k, split) in nodes.enumerated() where split.proto.opType == "Split" {
      guard split.outputs.count == 2,
        split.inputs.count == 1 || (split.inputs.count == 2 && split.inputs[1] < 0),
        split.proto.ints("split") == nil,
        split.proto.attributes["num_outputs"] == nil || split.proto.int("num_outputs", 2) == 2,
        let a = split.outputs.first, let b = split.outputs.last,
        let sigIdx = single(b), nodes[sigIdx].proto.opType == "Sigmoid",
        let mulIdx = single(nodes[sigIdx].outputs[0]), single(a) == mulIdx,
        nodes[mulIdx].proto.opType == "Mul",
        otherInput(nodes[mulIdx], nodes[sigIdx].outputs[0]) == a
      else { continue }
      var fused = OnnxNodeProto()
      fused.name = nodes[mulIdx].proto.name + "/fused_glu"
      fused.opType = OnnxOps.fusedGluOp
      fused.inputs = [valueNames[split.inputs[0]]]
      fused.outputs = nodes[mulIdx].proto.outputs
      fused.attributes["axis"] = .int(split.proto.int("axis", 0))
      nodes[mulIdx] = Node(proto: fused, inputs: [split.inputs[0]], outputs: nodes[mulIdx].outputs)
      remove.formUnion([k, sigIdx])
      fusedGluCount += 1
    }
    if !remove.isEmpty {
      nodes = nodes.enumerated().filter { !remove.contains($0.offset) }.map { $0.element }
    }
  }

  /// ConvTranspose → Slice(step 1, spatial axes only) becomes one ConvTranspose
  /// that only computes the cropped window (saves a full-size copy).
  private func fuseConvTransposeCrop() {
    let (consumers, producer) = graphIndex()
    _ = producer
    var remove = Set<Int>()
    for (k, ct) in nodes.enumerated() where ct.proto.opType == "ConvTranspose" {
      guard let y = ct.outputs.first, y >= 0, !isGraphOutput[y], consumers[y].count == 1,
        ct.inputs.count >= 2, ct.inputs[1] >= 0, let w = constants[ct.inputs[1]],
        (ct.proto.ints("pads") ?? []).allSatisfy({ $0 == 0 }), ct.proto.ints("output_shape") == nil,
        ct.proto.string("auto_pad", "NOTSET") == "NOTSET"
      else { continue }
      let si = consumers[y][0]
      let sl = nodes[si]
      guard sl.proto.opType == "Slice", sl.inputs.count >= 3, sl.inputs[0] == y else { continue }
      func constInts(_ slot: Int) -> [Int]? {
        guard slot < sl.inputs.count else { return nil }
        let v = sl.inputs[slot]
        guard v >= 0, let t = constants[v], t.dataType == .int64 else { return nil }
        return t.intValues()
      }
      guard let starts = constInts(1), let ends = constInts(2) else { continue }
      let rank = w.rank
      let axes = (constInts(3) ?? Array(0..<starts.count)).map { $0 < 0 ? $0 + rank : $0 }
      let steps = constInts(4) ?? [Int](repeating: 1, count: starts.count)
      guard rank >= 3, starts.count == ends.count, axes.count == starts.count,
        steps.allSatisfy({ $0 == 1 }),
        axes.allSatisfy({ $0 >= 2 && $0 < rank }), Set(axes).count == axes.count
      else { continue }
      var fused = ct.proto
      fused.outputs = sl.proto.outputs
      fused.name = ct.proto.name + "/fused_crop"
      fused.attributes["__crop_axes"] = .ints(axes)
      fused.attributes["__crop_starts"] = .ints(starts)
      fused.attributes["__crop_ends"] = .ints(ends)
      nodes[si] = Node(proto: fused, inputs: ct.inputs, outputs: sl.outputs)
      remove.insert(k)
      fusedCropCount += 1
    }
    if !remove.isEmpty {
      nodes = nodes.enumerated().filter { !remove.contains($0.offset) }.map { $0.element }
    }
  }

  /// Shape only reads metadata: run it right after its input is produced so it
  /// does not extend the input's lifetime (enables in-place reuse downstream).
  private func hoistShapeNodes() {
    var afterProducer: [Int: [Int]] = [:]  // producer node index → shape node indices
    var atStart: [Int] = []
    var hoisted = Set<Int>()
    let (_, producer) = graphIndex()
    for (k, n) in nodes.enumerated() where n.proto.opType == "Shape" {
      guard let v = n.inputs.first, v >= 0, constants[v] == nil else { continue }
      if producer[v] >= 0 {
        afterProducer[producer[v], default: []].append(k)
      } else {
        atStart.append(k)
      }
      hoisted.insert(k)
    }
    if hoisted.isEmpty { return }
    var order: [Node] = atStart.map { nodes[$0] }
    for (k, n) in nodes.enumerated() where !hoisted.contains(k) {
      order.append(n)
      for s in afterProducer[k] ?? [] { order.append(nodes[s]) }
    }
    nodes = order
  }

  /// MatMul(A,B) → Softmax(axis=-1) → MatMul(·,V) with single-consumer
  /// intermediates becomes one `__FusedAttention(A,B,V)` node.
  private func fuseAttention() {
    var consumers = [Int](repeating: 0, count: valueNames.count)
    for n in nodes {
      for i in n.inputs where i >= 0 { consumers[i] += 1 }
    }
    var producer = [Int](repeating: -1, count: valueNames.count)
    for (k, n) in nodes.enumerated() {
      for o in n.outputs where o >= 0 { producer[o] = k }
    }
    var remove = Set<Int>()
    for (k, sm) in nodes.enumerated() where sm.proto.opType == "Softmax" {
      guard opsetVersion >= 13, sm.proto.int("axis", -1) == -1, sm.inputs.count == 1,
        let s = sm.inputs.first, s >= 0, consumers[s] == 1, !isGraphOutput[s],
        let p = sm.outputs.first, p >= 0, consumers[p] == 1, !isGraphOutput[p],
        producer[s] >= 0, nodes[producer[s]].proto.opType == "MatMul"
      else { continue }
      guard
        let c = nodes.indices.first(where: { j in
          j > k && nodes[j].proto.opType == "MatMul" && nodes[j].inputs.count == 2
            && nodes[j].inputs[0] == p
        })
      else { continue }
      let mm1 = nodes[producer[s]]
      var fused = OnnxNodeProto()
      fused.name = nodes[c].proto.name + "/fused_attention"
      fused.opType = OnnxOps.fusedAttentionOp
      fused.inputs = [
        valueNames[mm1.inputs[0]], valueNames[mm1.inputs[1]], valueNames[nodes[c].inputs[1]],
      ]
      fused.outputs = nodes[c].proto.outputs
      // The fused node runs at the position of the second MatMul (all inputs
      // are available there since V precedes it).
      nodes[c] = Node(
        proto: fused, inputs: [mm1.inputs[0], mm1.inputs[1], nodes[c].inputs[1]],
        outputs: nodes[c].outputs)
      remove.insert(producer[s])
      remove.insert(k)
      fusedAttentionCount += 1
    }
    if !remove.isEmpty {
      nodes = nodes.enumerated().filter { !remove.contains($0.offset) }.map { $0.element }
    }
  }

  // MARK: - Running

  /// Float32 fast path. Inputs are referenced without copying; each requested
  /// output is copied into the caller buffer (count must equal element count).
  public func run(
    floatInputs: [String: (shape: [Int], data: UnsafeBufferPointer<Float>)],
    outputs: [String: UnsafeMutableBufferPointer<Float>],
    shouldCancel: (() -> Bool)?
  ) throws {
    var feeds: [String: OnnxTensor] = [:]
    for (name, v) in floatInputs {
      guard OnnxTensor.elementCount(v.shape) == v.data.count else {
        throw OnnxError.shape(
          "input \(name): shape \(v.shape) does not match \(v.data.count) elements")
      }
      let raw = UnsafeMutableRawPointer(
        mutating: v.data.baseAddress ?? UnsafePointer(bitPattern: 64)!)
      let st = OnnxStorage(borrowing: raw, byteCount: v.data.count * 4, keepAlive: nil)
      feeds[name] = OnnxTensor(shape: v.shape, dataType: .float, storage: st)
    }
    for name in outputs.keys where outputIds[name] == nil {
      throw OnnxError.missingInput("unknown output \(name)")
    }
    try execute(feeds, wanted: Set(outputs.keys), shouldCancel: shouldCancel) { name, t in
      guard let dst = outputs[name] else { return }
      guard t.count == dst.count else {
        throw OnnxError.shape(
          "output \(name): engine produced \(t.count) elements (\(t.shape)), buffer has \(dst.count)"
        )
      }
      let f = t.dataType == .float ? t : OnnxOps.castTensor(t, to: .float)
      if let d = dst.baseAddress, t.count > 0 { memcpy(d, f.rawPointer, t.count * 4) }
    }
  }

  /// Generic path (tests / small models): returns all graph outputs.
  public func run(_ inputs: [String: OnnxTensor]) throws -> [String: OnnxTensor] {
    var result: [String: OnnxTensor] = [:]
    try execute(inputs, wanted: Set(outputNames), shouldCancel: nil) { name, t in result[name] = t }
    return result
  }

  private func execute(
    _ feeds: [String: OnnxTensor], wanted: Set<String>, shouldCancel: (() -> Bool)?,
    emit: (String, OnnxTensor) throws -> Void
  ) throws {
    lock.lock()
    defer { lock.unlock() }
    var values = [OnnxTensor?](repeating: nil, count: valueNames.count)
    for name in inputNames {
      guard let t = feeds[name] else { throw OnnxError.missingInput(name) }
      let declared = inputShapes[name] ?? []
      if declared.count == t.rank {
        for (d, v) in zip(declared, t.shape) where d >= 0 && d != v {
          throw OnnxError.shape(
            "input \(name): shape \(t.shape) does not match declared \(declared)")
        }
      }
      values[inputIds[name]!] = t
    }
    var remaining = consumerCounts
    // Live-memory accounting (owned storages only, deduplicated).
    var liveRefs: [ObjectIdentifier: Int] = [:]
    var liveBytes = 0
    var peak = 0
    func retain(_ t: OnnxTensor) {
      guard t.storage.owned else { return }
      let key = ObjectIdentifier(t.storage)
      if let r = liveRefs[key] {
        liveRefs[key] = r + 1
      } else {
        liveRefs[key] = 1
        liveBytes += t.storage.byteCount
      }
    }
    func release(_ key: ObjectIdentifier, _ bytes: Int) {
      guard let r = liveRefs[key] else { return }
      if r <= 1 {
        liveRefs[key] = nil
        liveBytes -= bytes
      } else {
        liveRefs[key] = r - 1
      }
    }

    for node in nodes {
      if let cancel = shouldCancel, cancel() { throw CancellationError() }
      var ins: [OnnxTensor?] = []
      ins.reserveCapacity(node.inputs.count)
      var lastUse = [Bool](repeating: false, count: node.inputs.count)
      var dead: [(ObjectIdentifier, Int)] = []
      for (slot, i) in node.inputs.enumerated() {
        if i < 0 {
          ins.append(nil)
          continue
        }
        if let c = constants[i] {
          ins.append(c)
          continue
        }
        guard let v = values[i] else {
          throw OnnxError.missingInput(
            "value '\(valueNames[i])' needed by \(node.proto.opType) \(node.proto.name)")
        }
        ins.append(v)
        remaining[i] -= 1
        if remaining[i] == 0 && !isGraphOutput[i] {
          values[i] = nil
          lastUse[slot] = true
          if v.storage.owned { dead.append((ObjectIdentifier(v.storage), v.storage.byteCount)) }
        }
      }
      var reusable = [Bool](repeating: false, count: ins.count)
      for slot in 0..<ins.count where lastUse[slot] {
        // `values` no longer holds it: unique iff no other input/view shares the storage.
        if var t = ins[slot] {
          ins[slot] = nil
          reusable[slot] = t.storage.owned && isKnownUniquelyReferenced(&t.storage)
          ins[slot] = t
        }
      }
      let outs = try OnnxOps.execute(
        node.proto, inputs: ins, reusable: reusable, opset: opsetVersion)
      for (k, o) in node.outputs.enumerated() where o >= 0 {
        guard k < outs.count else {
          if node.proto.opType == "Split" || k == 0 {
            throw OnnxError.shape(
              "\(node.proto.opType) \(node.proto.name) produced \(outs.count) outputs, expected output #\(k)"
            )
          }
          continue  // optional trailing outputs (e.g. LayerNorm mean/invstd) not produced
        }
        if remaining[o] == 0 && !isGraphOutput[o] { continue }  // unused output
        values[o] = outs[k]
        retain(outs[k])
      }
      peak = max(peak, liveBytes)
      for (key, bytes) in dead { release(key, bytes) }
      dead.removeAll()
      ins.removeAll()
    }
    statsLock.lock()
    peakBytes = peak
    statsLock.unlock()
    for name in outputNames where wanted.contains(name) {
      let id = outputIds[name]!
      guard let t = values[id] ?? constants[id] else {
        throw OnnxError.missingInput("output \(name) not computed")
      }
      try emit(name, t)
    }
  }
}
