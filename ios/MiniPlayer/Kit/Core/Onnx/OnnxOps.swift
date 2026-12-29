// Operator kernels for the pure-Swift ONNX executor (float32 via Accelerate:
// cblas_sgemm for MatMul/Gemm/Conv/ConvTranspose, vDSP/vForce elementwise;
// int64 shape arithmetic in plain Swift). Opset 13–17 semantics, with
// fallbacks for the attribute-style variants of older opsets.

import Accelerate
import Foundation

enum OnnxOps {
  /// Op types accepted at load time (default ONNX domain).
  static let supported: Set<String> = [
    "Abs", "Add", "Cast", "Ceil", "Clip", "Concat", "Constant", "ConstantOfShape", "Conv",
    "ConvTranspose", "Cos", "Div", "Equal", "Erf", "Exp", "Expand", "Flatten", "Floor", "Gather",
    "Gemm", "Greater", "Identity", "InstanceNormalization", "LayerNormalization", "Less", "Log",
    "MatMul", "Max", "Min", "Mod", "Mul", "Neg", "Pad", "Pow", "Range", "Reciprocal",
    "ReduceMax", "ReduceMean", "ReduceMin", "ReduceProd", "ReduceSum", "Relu", "Reshape", "Shape",
    "Sigmoid", "Sin", "Slice", "Softmax", "Split", "Sqrt", "Squeeze", "Sub", "Tanh", "Tile",
    "Transpose", "Unsqueeze", "Where", fusedAttentionOp, fusedGeluOp, fusedGluOp,
  ]

  /// Internal ops produced by load-time fusion (never accepted from model files).
  static let fusedAttentionOp = "__FusedAttention"  // MatMul→Softmax→MatMul
  static let fusedGeluOp = "__FusedGELU"  // x*0.5*(1+erf(x/c)) ; attr "divisor"
  static let fusedGluOp = "__FusedGLU"  // Split(2)→Sigmoid(b)→Mul(a,·) ; attr "axis"

  struct Context {
    let node: OnnxNodeProto
    let inputs: [OnnxTensor?]
    /// `reusable[i]`: input i is dead after this node and uniquely owned, so its
    /// buffer may be overwritten in place.
    let reusable: [Bool]
    let opset: Int

    func input(_ i: Int) throws -> OnnxTensor {
      guard i < inputs.count, let t = inputs[i] else {
        throw OnnxError.missingInput("\(node.opType) node \(node.name) input #\(i)")
      }
      return t
    }

    func optionalInput(_ i: Int) -> OnnxTensor? { i < inputs.count ? inputs[i] : nil }

    func floatInput(_ i: Int) throws -> OnnxTensor {
      let t = try input(i)
      guard t.dataType == .float else {
        throw OnnxError.type(
          "\(node.opType) node \(node.name) input #\(i) must be float, got \(t.dataType)")
      }
      return t
    }

    func unsupported(_ detail: String) -> OnnxError {
      .unsupportedOperator(op: node.opType, node: node.name, detail: detail)
    }

    /// Output buffer of `shape`/`dataType`, reusing a dead same-sized input when possible.
    func output(_ shape: [Int], _ dataType: OnnxDataType, reuseFrom candidates: [Int] = [])
      -> OnnxTensor
    {
      let n = OnnxTensor.elementCount(shape)
      for i in candidates where i < inputs.count && i < reusable.count && reusable[i] {
        guard let t = inputs[i], t.dataType == dataType, t.byteOffset == 0, t.storage.owned,
          t.storage.byteCount == n * dataType.byteSize
        else { continue }
        return OnnxTensor(shape: shape, dataType: dataType, storage: t.storage)
      }
      return OnnxTensor(uninitialized: shape, dataType: dataType)
    }
  }

  // MARK: - Dispatch

  static func execute(_ node: OnnxNodeProto, inputs: [OnnxTensor?], reusable: [Bool], opset: Int)
    throws -> [OnnxTensor]
  {
    let c = Context(node: node, inputs: inputs, reusable: reusable, opset: opset)
    switch node.opType {
    case "Add": return [try binary(c, .add)]
    case "Sub": return [try binary(c, .sub)]
    case "Mul": return [try binary(c, .mul)]
    case "Div": return [try binary(c, .div)]
    case "Pow": return [try binary(c, .pow)]
    case "Mod": return [try binary(c, node.int("fmod", 0) == 1 ? .fmod : .mod)]
    case "Max": return [try variadic(c, .max)]
    case "Min": return [try variadic(c, .min)]
    case "Equal": return [try compare(c, .equal)]
    case "Less": return [try compare(c, .less)]
    case "Greater": return [try compare(c, .greater)]
    case "Where": return [try whereOp(c)]
    case "Abs", "Ceil", "Cos", "Erf", "Exp", "Floor", "Log", "Neg", "Reciprocal", "Relu", "Sigmoid",
      "Sin", "Sqrt", "Tanh":
      return [try unary(c)]
    case "Clip": return [try clip(c)]
    case "Cast": return [try cast(c)]
    case "Constant": return [try constant(c)]
    case "ConstantOfShape": return [try constantOfShape(c)]
    case "Identity": return [try c.input(0)]
    case "Shape": return [try shapeOp(c)]
    case "Reshape": return [try reshape(c)]
    case "Flatten": return [try flatten(c)]
    case "Squeeze": return [try squeeze(c)]
    case "Unsqueeze": return [try unsqueeze(c)]
    case "Concat": return [try concat(c)]
    case "Split": return try split(c)
    case "Slice": return [try slice(c)]
    case "Gather": return [try gather(c)]
    case "Transpose": return [try transpose(c)]
    case "Expand": return [try expand(c)]
    case "Tile": return [try tile(c)]
    case "Range": return [try range(c)]
    case "Pad": return [try pad(c)]
    case "ReduceMean", "ReduceSum", "ReduceProd", "ReduceMax", "ReduceMin": return [try reduce(c)]
    case "Softmax": return [try softmax(c)]
    case "LayerNormalization": return [try layerNorm(c)]
    case "InstanceNormalization": return [try instanceNorm(c)]
    case "MatMul": return [try matmul(c)]
    case "Gemm": return [try gemm(c)]
    case "Conv": return [try conv(c)]
    case "ConvTranspose": return [try convTranspose(c)]
    case fusedAttentionOp: return [try fusedAttention(c)]
    case fusedGeluOp: return [try fusedGelu(c)]
    case fusedGluOp: return [try fusedGlu(c)]
    default: throw c.unsupported("not implemented")
    }
  }

  // MARK: - Utilities

  static let cpuCount = max(1, ProcessInfo.processInfo.activeProcessorCount)

  /// Splits 0..<n into chunks of at least `grain` items and runs them concurrently.
  static func parallelFor(_ n: Int, grain: Int, _ body: (Range<Int>) -> Void) {
    if n <= 0 { return }
    if n <= grain || cpuCount == 1 {
      body(0..<n)
      return
    }
    let chunks = min(cpuCount * 4, (n + grain - 1) / grain)
    let per = (n + chunks - 1) / chunks
    DispatchQueue.concurrentPerform(iterations: chunks) { k in
      let s = k * per
      let e = min(n, s + per)
      if s < e { body(s..<e) }
    }
  }

  static func contiguousStrides(_ shape: [Int]) -> [Int] {
    var s = [Int](repeating: 1, count: shape.count)
    var acc = 1
    for i in stride(from: shape.count - 1, through: 0, by: -1) {
      s[i] = acc
      acc *= shape[i]
    }
    return s
  }

  static func normAxis(_ axis: Int, _ rank: Int, _ c: Context) throws -> Int {
    let a = axis < 0 ? axis + rank : axis
    guard a >= 0 && a < max(rank, 1) else {
      throw OnnxError.shape(
        "\(c.node.opType) \(c.node.name): axis \(axis) out of range for rank \(rank)")
    }
    return a
  }

  static func broadcastShape(_ a: [Int], _ b: [Int]) throws -> [Int] {
    let r = max(a.count, b.count)
    var out = [Int](repeating: 1, count: r)
    for i in 0..<r {
      let da = i < r - a.count ? 1 : a[i - (r - a.count)]
      let db = i < r - b.count ? 1 : b[i - (r - b.count)]
      if da == db || db == 1 {
        out[i] = da
      } else if da == 1 {
        out[i] = db
      } else {
        throw OnnxError.shape("cannot broadcast \(a) with \(b)")
      }
    }
    return out
  }

  /// Element strides of `shape` broadcast to `outShape` (0 on broadcast dims).
  static func broadcastStrides(_ shape: [Int], to outShape: [Int]) -> [Int] {
    let r = outShape.count
    let cs = contiguousStrides(shape)
    var s = [Int](repeating: 0, count: r)
    for i in 0..<r {
      let j = i - (r - shape.count)
      if j >= 0 && shape[j] != 1 { s[i] = cs[j] }
    }
    return s
  }

  /// Collapses adjacent dims that are jointly contiguous for every stride set and
  /// drops size-1 dims. Returns (shape, strides per operand).
  static func coalesce(_ shape: [Int], _ strides: [[Int]]) -> ([Int], [[Int]]) {
    var dims: [Int] = []
    var st: [[Int]] = Array(repeating: [], count: strides.count)
    for i in 0..<shape.count where shape[i] != 1 {
      if let last = dims.last {
        var mergeable = true
        for k in 0..<strides.count where st[k].last! != strides[k][i] * shape[i] {
          mergeable = false
          break
        }
        if mergeable {
          dims[dims.count - 1] = last * shape[i]
          for k in 0..<strides.count { st[k][st[k].count - 1] = strides[k][i] }
          continue
        }
      }
      dims.append(shape[i])
      for k in 0..<strides.count { st[k].append(strides[k][i]) }
    }
    if dims.isEmpty {
      dims = [1]
      for k in 0..<strides.count { st[k] = [0] }
    }
    return (dims, st)
  }

  /// Copies a strided view (element strides, may be 0 or negative) into a
  /// contiguous destination.
  static func stridedCopy(
    src: UnsafeRawPointer, srcStrides: [Int], shape: [Int],
    dst: UnsafeMutableRawPointer, elemSize: Int
  ) {
    let total = OnnxTensor.elementCount(shape)
    if total == 0 { return }
    let (dims, sts) = coalesce(shape, [srcStrides, contiguousStrides(shape)])
    let ss = sts[0]
    let rank = dims.count
    let inner = dims[rank - 1]
    let innerStride = ss[rank - 1]
    let outer = total / inner
    let outerDims = Array(dims[0..<(rank - 1)])
    let outerStrides = Array(ss[0..<(rank - 1)])
    let grain = max(1, (1 << 16) / max(inner, 1))
    parallelFor(outer, grain: grain) { r in
      // Decompose the first outer index, then advance with counters.
      var idx = [Int](repeating: 0, count: outerDims.count)
      var rem = r.lowerBound
      var off = 0
      for d in stride(from: outerDims.count - 1, through: 0, by: -1) {
        idx[d] = rem % outerDims[d]
        rem /= outerDims[d]
        off += idx[d] * outerStrides[d]
      }
      for o in r {
        let d0 = dst + o * inner * elemSize
        let s0 = src + off * elemSize
        if innerStride == 1 {
          memcpy(d0, s0, inner * elemSize)
        } else {
          switch elemSize {
          case 4:
            let sp = s0.assumingMemoryBound(to: UInt32.self)
            let dp = d0.assumingMemoryBound(to: UInt32.self)
            for i in 0..<inner { dp[i] = sp[i * innerStride] }
          case 8:
            let sp = s0.assumingMemoryBound(to: UInt64.self)
            let dp = d0.assumingMemoryBound(to: UInt64.self)
            for i in 0..<inner { dp[i] = sp[i * innerStride] }
          default:
            for i in 0..<inner {
              memcpy(d0 + i * elemSize, s0 + i * innerStride * elemSize, elemSize)
            }
          }
        }
        // advance
        var d = outerDims.count - 1
        while d >= 0 {
          idx[d] += 1
          off += outerStrides[d]
          if idx[d] < outerDims[d] { break }
          off -= outerStrides[d] * outerDims[d]
          idx[d] = 0
          d -= 1
        }
      }
    }
  }

  /// True when a strided view with the given shape/strides is a dense row-major block.
  static func isContiguousView(_ shape: [Int], _ strides: [Int]) -> Bool {
    var expected = 1
    for i in stride(from: shape.count - 1, through: 0, by: -1) where shape[i] != 1 {
      if strides[i] != expected { return false }
      expected *= shape[i]
    }
    return true
  }

  static func view(_ t: OnnxTensor, shape: [Int], elementOffset: Int) -> OnnxTensor {
    OnnxTensor(
      shape: shape, dataType: t.dataType, storage: t.storage,
      byteOffset: t.byteOffset + elementOffset * t.dataType.byteSize)
  }

  /// Materializes `t` viewed with `shape`/`strides` starting at `offset` (elements),
  /// zero-copy when the view is dense.
  static func materialize(_ t: OnnxTensor, shape: [Int], strides: [Int], offset: Int) -> OnnxTensor
  {
    if OnnxTensor.elementCount(shape) == 0 {
      return OnnxTensor(uninitialized: shape, dataType: t.dataType)
    }
    if isContiguousView(shape, strides) { return view(t, shape: shape, elementOffset: offset) }
    let out = OnnxTensor(uninitialized: shape, dataType: t.dataType)
    let es = t.dataType.byteSize
    stridedCopy(
      src: UnsafeRawPointer(t.rawPointer + offset * es), srcStrides: strides, shape: shape,
      dst: out.rawPointer, elemSize: es)
    return out
  }

  // MARK: - Elementwise binary

  enum BinOp { case add, sub, mul, div, pow, mod, fmod, max, min }

  static func binary(_ c: Context, _ op: BinOp) throws -> OnnxTensor {
    let a = try c.input(0)
    let b = try c.input(1)
    let outShape = try broadcastShape(a.shape, b.shape)
    if op == .pow && a.dataType == .float {
      // Exponent may be int64 in ONNX; normalize to float.
      let bf = b.dataType == .float ? b : castTensor(b, to: .float)
      return try floatBinary(c, op, a, bf, outShape)
    }
    guard a.dataType == b.dataType else {
      throw OnnxError.type(
        "\(c.node.opType) \(c.node.name): mismatched types \(a.dataType)/\(b.dataType)")
    }
    switch a.dataType {
    case .float: return try floatBinary(c, op, a, b, outShape)
    case .int64: return try int64Binary(c, op, a, b, outShape)
    case .bool: throw c.unsupported("bool arithmetic")
    }
  }

  static func variadic(_ c: Context, _ op: BinOp) throws -> OnnxTensor {
    var acc = try c.input(0)
    for i in 1..<c.inputs.count {
      guard let b = c.inputs[i] else { continue }
      let shape = try broadcastShape(acc.shape, b.shape)
      let sub = Context(node: c.node, inputs: [acc, b], reusable: [false, false], opset: c.opset)
      acc =
        acc.dataType == .float
        ? try floatBinary(sub, op, acc, b, shape) : try int64Binary(sub, op, acc, b, shape)
    }
    return acc
  }

  /// Runs `kernel(aOff, aStride, bOff, bStride, outOff, n)` over the broadcast
  /// iteration space, innermost dimension vectorized, rows in parallel.
  static func broadcastLoop(
    _ aShape: [Int], _ bShape: [Int], _ outShape: [Int],
    _ kernel: (Int, Int, Int, Int, Int, Int) -> Void
  ) {
    let total = OnnxTensor.elementCount(outShape)
    if total == 0 { return }
    let (dims, sts) = coalesce(
      outShape,
      [
        broadcastStrides(aShape, to: outShape),
        broadcastStrides(bShape, to: outShape),
      ])
    let rank = dims.count
    let inner = dims[rank - 1]
    let sa = sts[0][rank - 1]
    let sb = sts[1][rank - 1]
    let outer = total / inner
    let od = Array(dims[0..<(rank - 1)])
    let oa = Array(sts[0][0..<(rank - 1)])
    let ob = Array(sts[1][0..<(rank - 1)])
    if outer == 1 {
      // One long run: split into parallel chunks.
      let chunk = 1 << 16
      let nChunks = (inner + chunk - 1) / chunk
      parallelFor(nChunks, grain: 2) { r in
        for k in r {
          let s = k * chunk
          let n = min(chunk, inner - s)
          kernel(s * sa, sa, s * sb, sb, s, n)
        }
      }
      return
    }
    let grain = max(1, (1 << 15) / inner)
    parallelFor(outer, grain: grain) { r in
      for o in r {
        var rem = o
        var offA = 0
        var offB = 0
        for d in stride(from: od.count - 1, through: 0, by: -1) {
          let i = rem % od[d]
          rem /= od[d]
          offA += i * oa[d]
          offB += i * ob[d]
        }
        kernel(offA, sa, offB, sb, o * inner, inner)
      }
    }
  }

  static func floatBinary(
    _ c: Context, _ op: BinOp, _ a: OnnxTensor, _ b: OnnxTensor, _ outShape: [Int]
  ) throws -> OnnxTensor {
    var candidates: [Int] = []
    if a.shape == outShape { candidates.append(0) }
    if b.shape == outShape { candidates.append(1) }
    let out = c.output(outShape, .float, reuseFrom: candidates)
    let pa = a.floatPointer
    let pb = b.floatPointer
    let po = out.floatPointer
    broadcastLoop(a.shape, b.shape, outShape) { oa, sa, ob, sb, oo, n in
      floatKernel(op, pa + oa, sa, pb + ob, sb, po + oo, n)
    }
    return out
  }

  static func scalarOp(_ op: BinOp, _ x: Float, _ y: Float) -> Float {
    switch op {
    case .add: return x + y
    case .sub: return x - y
    case .mul: return x * y
    case .div: return x / y
    case .pow: return powf(x, y)
    case .mod, .fmod: return fmodf(x, y)
    case .max: return Swift.max(x, y)
    case .min: return Swift.min(x, y)
    }
  }

  static func floatKernel(
    _ op: BinOp, _ a: UnsafeMutablePointer<Float>, _ sa: Int,
    _ b: UnsafeMutablePointer<Float>, _ sb: Int,
    _ c: UnsafeMutablePointer<Float>, _ n: Int
  ) {
    let len = vDSP_Length(n)
    if sa == 0 && sb == 0 {
      var v = scalarOp(op, a[0], b[0])
      vDSP_vfill(&v, c, 1, len)
      return
    }
    switch op {
    case .add:
      if sb == 0 {
        var s = b[0]
        vDSP_vsadd(a, sa, &s, c, 1, len)
      } else if sa == 0 {
        var s = a[0]
        vDSP_vsadd(b, sb, &s, c, 1, len)
      } else {
        vDSP_vadd(a, sa, b, sb, c, 1, len)
      }
    case .sub:
      if sb == 0 {
        var s = -b[0]
        vDSP_vsadd(a, sa, &s, c, 1, len)
      } else if sa == 0 {
        var m: Float = -1
        var s = a[0]
        vDSP_vsmsa(b, sb, &m, &s, c, 1, len)
      } else {
        vDSP_vsub(b, sb, a, sa, c, 1, len)
      }
    case .mul:
      if sb == 0 {
        var s = b[0]
        vDSP_vsmul(a, sa, &s, c, 1, len)
      } else if sa == 0 {
        var s = a[0]
        vDSP_vsmul(b, sb, &s, c, 1, len)
      } else {
        vDSP_vmul(a, sa, b, sb, c, 1, len)
      }
    case .div:
      if sb == 0 {
        var s = b[0]
        vDSP_vsdiv(a, sa, &s, c, 1, len)
      } else if sa == 0 {
        var s = a[0]
        vDSP_svdiv(&s, b, sb, c, 1, len)
      } else {
        vDSP_vdiv(b, sb, a, sa, c, 1, len)
      }
    case .max:
      if sa == 1 && sb == 1 {
        vDSP_vmax(a, 1, b, 1, c, 1, len)
      } else {
        for i in 0..<n { c[i] = Swift.max(a[i * sa], b[i * sb]) }
      }
    case .min:
      if sa == 1 && sb == 1 {
        vDSP_vmin(a, 1, b, 1, c, 1, len)
      } else {
        for i in 0..<n { c[i] = Swift.min(a[i * sa], b[i * sb]) }
      }
    case .pow:
      if sb == 0 && b[0] == 2 {
        vDSP_vsq(a, sa, c, 1, len)
      } else if sb == 0 && b[0] == 0.5 && sa == 1 {
        var cnt = Int32(n)
        vvsqrtf(c, a, &cnt)
      } else {
        for i in 0..<n { c[i] = powf(a[i * sa], b[i * sb]) }
      }
    case .mod, .fmod:
      for i in 0..<n {
        let x = a[i * sa]
        let y = b[i * sb]
        var r = fmodf(x, y)
        if op == .mod && r != 0 && ((r < 0) != (y < 0)) { r += y }
        c[i] = r
      }
    }
  }

  static func int64Binary(
    _ c: Context, _ op: BinOp, _ a: OnnxTensor, _ b: OnnxTensor, _ outShape: [Int]
  ) throws -> OnnxTensor {
    let out = OnnxTensor(uninitialized: outShape, dataType: .int64)
    let pa = a.int64Pointer
    let pb = b.int64Pointer
    let po = out.int64Pointer
    var divByZero = false
    broadcastLoop(a.shape, b.shape, outShape) { oa, sa, ob, sb, oo, n in
      for i in 0..<n {
        let x = pa[oa + i * sa]
        let y = pb[ob + i * sb]
        let r: Int64
        switch op {
        case .add: r = x &+ y
        case .sub: r = x &- y
        case .mul: r = x &* y
        case .div:
          if y == 0 { divByZero = true; r = 0 } else { r = x / y }
        case .mod:
          if y == 0 {
            divByZero = true; r = 0
          } else {
            var m = x % y
            if m != 0 && ((m < 0) != (y < 0)) { m += y }
            r = m
          }
        case .fmod:
          if y == 0 { divByZero = true; r = 0 } else { r = x % y }
        case .pow:
          var acc: Int64 = 1
          var e = y
          while e > 0 { acc = acc &* x; e -= 1 }
          r = acc
        case .max: r = Swift.max(x, y)
        case .min: r = Swift.min(x, y)
        }
        po[oo + i] = r
      }
    }
    if divByZero {
      throw OnnxError.shape("\(c.node.opType) \(c.node.name): integer division by zero")
    }
    return out
  }

  enum CmpOp { case equal, less, greater }

  static func compare(_ c: Context, _ op: CmpOp) throws -> OnnxTensor {
    let a = try c.input(0)
    let b = try c.input(1)
    let outShape = try broadcastShape(a.shape, b.shape)
    let out = OnnxTensor(uninitialized: outShape, dataType: .bool)
    let po = out.boolPointer
    let fa = a.dataType == .float ? a : castTensor(a, to: .float)
    let fb = b.dataType == .float ? b : castTensor(b, to: .float)
    if a.dataType == .int64 && b.dataType == .int64 {
      let pa = a.int64Pointer
      let pb = b.int64Pointer
      broadcastLoop(a.shape, b.shape, outShape) { oa, sa, ob, sb, oo, n in
        for i in 0..<n {
          let x = pa[oa + i * sa]
          let y = pb[ob + i * sb]
          let r = op == .equal ? x == y : (op == .less ? x < y : x > y)
          po[oo + i] = r ? 1 : 0
        }
      }
      return out
    }
    let pa = fa.floatPointer
    let pb = fb.floatPointer
    broadcastLoop(a.shape, b.shape, outShape) { oa, sa, ob, sb, oo, n in
      for i in 0..<n {
        let x = pa[oa + i * sa]
        let y = pb[ob + i * sb]
        let r = op == .equal ? x == y : (op == .less ? x < y : x > y)
        po[oo + i] = r ? 1 : 0
      }
    }
    return out
  }

  static func whereOp(_ c: Context) throws -> OnnxTensor {
    let cond = try c.input(0)
    let x = try c.input(1)
    let y = try c.input(2)
    guard x.dataType == y.dataType else { throw OnnxError.type("Where: mismatched types") }
    let shape = try broadcastShape(try broadcastShape(cond.shape, x.shape), y.shape)
    let cc = cond.dataType == .bool ? cond : castTensor(cond, to: .bool)
    let ce = expandTo(cc, shape)
    let xe = expandTo(x, shape)
    let ye = expandTo(y, shape)
    let out = OnnxTensor(uninitialized: shape, dataType: x.dataType)
    let es = x.dataType.byteSize
    let pc = ce.boolPointer
    for i in 0..<out.count {
      memcpy(out.rawPointer + i * es, (pc[i] != 0 ? xe.rawPointer : ye.rawPointer) + i * es, es)
    }
    return out
  }

  static func expandTo(_ t: OnnxTensor, _ shape: [Int]) -> OnnxTensor {
    if t.shape == shape { return t }
    return materialize(t, shape: shape, strides: broadcastStrides(t.shape, to: shape), offset: 0)
  }

  // MARK: - Elementwise unary

  static func unary(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let op = c.node.opType
    if x.dataType == .int64 {
      let out = OnnxTensor(uninitialized: x.shape, dataType: .int64)
      let p = x.int64Pointer
      let q = out.int64Pointer
      for i in 0..<x.count {
        switch op {
        case "Neg": q[i] = -p[i]
        case "Abs": q[i] = Swift.abs(p[i])
        case "Relu": q[i] = Swift.max(p[i], 0)
        case "Ceil", "Floor": q[i] = p[i]
        default: throw c.unsupported("int64 \(op)")
        }
      }
      return out
    }
    guard x.dataType == .float else { throw c.unsupported("\(x.dataType) input") }
    let out = c.output(x.shape, .float, reuseFrom: [0])
    let src = x.floatPointer
    let dst = out.floatPointer
    let n = x.count
    let chunk = 1 << 14
    parallelFor((n + chunk - 1) / chunk, grain: 4) { r in
      for k in r {
        let s = k * chunk
        let len = min(chunk, n - s)
        unaryKernel(op, src + s, dst + s, len)
      }
    }
    return out
  }

  static func unaryKernel(
    _ op: String, _ a: UnsafeMutablePointer<Float>, _ c: UnsafeMutablePointer<Float>, _ n: Int
  ) {
    var cnt = Int32(n)
    let len = vDSP_Length(n)
    switch op {
    case "Abs": vDSP_vabs(a, 1, c, 1, len)
    case "Ceil": vvceilf(c, a, &cnt)
    case "Floor": vvfloorf(c, a, &cnt)
    case "Cos": vvcosf(c, a, &cnt)
    case "Sin": vvsinf(c, a, &cnt)
    case "Exp": vvexpf(c, a, &cnt)
    case "Log": vvlogf(c, a, &cnt)
    case "Neg": vDSP_vneg(a, 1, c, 1, len)
    case "Reciprocal": vvrecf(c, a, &cnt)
    case "Sqrt": vvsqrtf(c, a, &cnt)
    case "Tanh": vvtanhf(c, a, &cnt)
    case "Relu":
      var z: Float = 0
      vDSP_vthr(a, 1, &z, c, 1, len)
    case "Sigmoid":
      // 1 / (1 + exp(-x))
      vDSP_vneg(a, 1, c, 1, len)
      vvexpf(c, c, &cnt)
      var one: Float = 1
      vDSP_vsadd(c, 1, &one, c, 1, len)
      vvrecf(c, c, &cnt)
    case "Erf":
      for i in 0..<n { c[i] = erff(a[i]) }
    default:
      break
    }
  }

  static func clip(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    var lo = -Float.greatestFiniteMagnitude
    var hi = Float.greatestFiniteMagnitude
    if c.opset < 11 {
      lo = c.node.float("min", lo)
      hi = c.node.float("max", hi)
    } else {
      if let m = c.optionalInput(1) { lo = Float(m.scalarDouble()) }
      if let m = c.optionalInput(2) { hi = Float(m.scalarDouble()) }
    }
    let out = c.output(x.shape, .float, reuseFrom: [0])
    vDSP_vclip(x.floatPointer, 1, &lo, &hi, out.floatPointer, 1, vDSP_Length(x.count))
    return out
  }

  // MARK: - Type / constants

  static func castTensor(_ t: OnnxTensor, to dt: OnnxDataType) -> OnnxTensor {
    if t.dataType == dt { return t }
    let out = OnnxTensor(uninitialized: t.shape, dataType: dt)
    let n = t.count
    switch (t.dataType, dt) {
    case (.int64, .float):
      let p = t.int64Pointer, q = out.floatPointer
      for i in 0..<n { q[i] = Float(p[i]) }
    case (.float, .int64):
      let p = t.floatPointer, q = out.int64Pointer
      for i in 0..<n {
        let v = p[i]
        q[i] = v.isFinite ? Int64(Swift.max(Swift.min(v, 9.2e18), -9.2e18)) : 0
      }
    case (.bool, .float):
      let p = t.boolPointer, q = out.floatPointer
      for i in 0..<n { q[i] = p[i] != 0 ? 1 : 0 }
    case (.bool, .int64):
      let p = t.boolPointer, q = out.int64Pointer
      for i in 0..<n { q[i] = p[i] != 0 ? 1 : 0 }
    case (.float, .bool):
      let p = t.floatPointer, q = out.boolPointer
      for i in 0..<n { q[i] = p[i] != 0 ? 1 : 0 }
    case (.int64, .bool):
      let p = t.int64Pointer, q = out.boolPointer
      for i in 0..<n { q[i] = p[i] != 0 ? 1 : 0 }
    default:
      break
    }
    return out
  }

  static func dataType(onnx code: Int) -> OnnxDataType? {
    switch code {
    case 1, 10, 11, 16: return .float  // float, float16, double, bfloat16 → float32
    case 2, 3, 4, 5, 6, 7, 12, 13: return .int64
    case 9: return .bool
    default: return nil
    }
  }

  static func cast(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let to = c.node.int("to", 1)
    guard let dt = dataType(onnx: to) else { throw c.unsupported("Cast to type \(to)") }
    if to == 6 && x.dataType == .float {
      // int32 truncation semantics are the same as int64 for in-range values.
      return castTensor(x, to: .int64)
    }
    return castTensor(x, to: dt)
  }

  static func constant(_ c: Context) throws -> OnnxTensor {
    let a = c.node.attributes
    if case .tensor(let t)? = a["value"] { return t }
    if case .float(let f)? = a["value_float"] { return .scalar(f) }
    if case .int(let i)? = a["value_int"] { return .scalar(Int64(i)) }
    if case .floats(let f)? = a["value_floats"] { return OnnxTensor(shape: [f.count], floats: f) }
    if case .ints(let v)? = a["value_ints"] {
      return OnnxTensor(shape: [v.count], int64s: v.map { Int64($0) })
    }
    throw c.unsupported("Constant without a supported value attribute")
  }

  static func constantOfShape(_ c: Context) throws -> OnnxTensor {
    let shape = try c.input(0).intValues()
    var value = OnnxTensor.scalar(Float(0))
    if case .tensor(let t)? = c.node.attributes["value"] { value = t }
    let out = OnnxTensor(uninitialized: shape, dataType: value.dataType)
    let es = value.dataType.byteSize
    let n = out.count
    if value.dataType == .float {
      var v = value.floatPointer[0]
      vDSP_vfill(&v, out.floatPointer, 1, vDSP_Length(n))
    } else {
      for i in 0..<n { memcpy(out.rawPointer + i * es, value.rawPointer, es) }
    }
    return out
  }

  // MARK: - Shape manipulation

  static func shapeOp(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let r = x.rank
    var s = c.node.int("start", 0)
    var e = c.node.int("end", r)
    if s < 0 { s += r }
    if e < 0 { e += r }
    s = Swift.min(Swift.max(s, 0), r)
    e = Swift.min(Swift.max(e, 0), r)
    let dims = s < e ? Array(x.shape[s..<e]) : []
    return OnnxTensor(shape: [dims.count], int64s: dims.map { Int64($0) })
  }

  static func reshape(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    var target: [Int]
    if let s = c.optionalInput(1) {
      target = s.intValues()
    } else if let s = c.node.ints("shape") {
      target = s
    } else {
      throw c.unsupported("Reshape without shape")
    }
    let allowZero = c.node.int("allowzero", 0) == 1
    var inferIdx = -1
    var known = 1
    for i in 0..<target.count {
      if target[i] == 0 && !allowZero {
        guard i < x.rank else {
          throw OnnxError.shape("Reshape \(c.node.name): 0 dim beyond input rank")
        }
        target[i] = x.shape[i]
      }
      if target[i] == -1 {
        guard inferIdx < 0 else { throw OnnxError.shape("Reshape \(c.node.name): multiple -1") }
        inferIdx = i
      } else {
        known *= target[i]
      }
    }
    if inferIdx >= 0 {
      guard known != 0 else {
        throw OnnxError.shape("Reshape \(c.node.name): cannot infer -1 with zero dims")
      }
      target[inferIdx] = x.count / known
    }
    guard OnnxTensor.elementCount(target) == x.count else {
      throw OnnxError.shape(
        "Reshape \(c.node.name): \(x.shape) -> \(target) element count mismatch")
    }
    return x.reshaped(target)
  }

  static func flatten(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    var axis = c.node.int("axis", 1)
    if axis < 0 { axis += x.rank }
    let a = OnnxTensor.elementCount(Array(x.shape[0..<axis]))
    return x.reshaped([a, a == 0 ? 0 : x.count / Swift.max(a, 1)])
  }

  static func axesArg(_ c: Context, inputIndex: Int) -> [Int]? {
    if let t = c.optionalInput(inputIndex) { return t.intValues() }
    return c.node.ints("axes")
  }

  static func squeeze(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    var shape = x.shape
    if let axes = axesArg(c, inputIndex: 1) {
      let norm = try Set(axes.map { try normAxis($0, x.rank, c) })
      for a in norm where shape[a] != 1 {
        throw OnnxError.shape("Squeeze \(c.node.name): dim \(a) is \(shape[a]), not 1")
      }
      shape = x.shape.enumerated().filter { !norm.contains($0.offset) }.map { $0.element }
    } else {
      shape = shape.filter { $0 != 1 }
    }
    return x.reshaped(shape)
  }

  static func unsqueeze(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    guard let axes = axesArg(c, inputIndex: 1) else {
      throw c.unsupported("Unsqueeze without axes")
    }
    let outRank = x.rank + axes.count
    let norm = Set(try axes.map { try normAxis($0, outRank, c) })
    guard norm.count == axes.count else {
      throw OnnxError.shape("Unsqueeze \(c.node.name): duplicate axes")
    }
    var shape: [Int] = []
    var src = 0
    for i in 0..<outRank {
      if norm.contains(i) {
        shape.append(1)
      } else {
        shape.append(x.shape[src])
        src += 1
      }
    }
    return x.reshaped(shape)
  }

  static func concat(_ c: Context) throws -> OnnxTensor {
    let ts = c.inputs.compactMap { $0 }
    guard let first = ts.first else {
      throw OnnxError.missingInput("Concat \(c.node.name): no inputs")
    }
    let axis = try normAxis(c.node.int("axis", 0), first.rank, c)
    var outShape = first.shape
    var total = 0
    for t in ts {
      guard t.rank == first.rank, t.dataType == first.dataType else {
        throw OnnxError.shape("Concat \(c.node.name): rank/type mismatch")
      }
      for d in 0..<t.rank where d != axis && t.shape[d] != first.shape[d] {
        throw OnnxError.shape("Concat \(c.node.name): \(t.shape) vs \(first.shape)")
      }
      total += t.shape[axis]
    }
    outShape[axis] = total
    let out = OnnxTensor(uninitialized: outShape, dataType: first.dataType)
    let es = first.dataType.byteSize
    let outer = OnnxTensor.elementCount(Array(outShape[0..<axis]))
    let inner = OnnxTensor.elementCount(Array(outShape[(axis + 1)...]))
    let rowOut = total * inner * es
    var colOff = 0
    for t in ts {
      let rowIn = t.shape[axis] * inner * es
      if rowIn > 0 {
        let src = t.rawPointer
        let dst = out.rawPointer + colOff
        parallelFor(outer, grain: Swift.max(1, (1 << 18) / Swift.max(rowIn, 1))) { r in
          for o in r { memcpy(dst + o * rowOut, src + o * rowIn, rowIn) }
        }
      }
      colOff += rowIn
    }
    return out
  }

  static func split(_ c: Context) throws -> [OnnxTensor] {
    let x = try c.input(0)
    let axis = try normAxis(c.node.int("axis", 0), x.rank, c)
    let nOut = c.node.outputs.count
    let dim = x.shape[axis]
    var sizes: [Int]
    if let s = c.optionalInput(1) {
      sizes = s.intValues()
    } else if let s = c.node.ints("split") {
      sizes = s
    } else {
      let k = c.node.int("num_outputs", nOut)
      let per = (dim + k - 1) / k
      sizes = (0..<k).map { i in Swift.max(0, Swift.min(per, dim - i * per)) }
    }
    guard sizes.reduce(0, +) == dim else {
      throw OnnxError.shape("Split \(c.node.name): sizes \(sizes) do not sum to \(dim)")
    }
    let outer = OnnxTensor.elementCount(Array(x.shape[0..<axis]))
    let inner = OnnxTensor.elementCount(Array(x.shape[(axis + 1)...]))
    let es = x.dataType.byteSize
    var outs: [OnnxTensor] = []
    var start = 0
    for s in sizes {
      var shape = x.shape
      shape[axis] = s
      if outer == 1 {
        outs.append(view(x, shape: shape, elementOffset: start * inner))
      } else {
        let out = OnnxTensor(uninitialized: shape, dataType: x.dataType)
        let rowIn = dim * inner * es
        let rowOut = s * inner * es
        let src = x.rawPointer + start * inner * es
        let dst = out.rawPointer
        if rowOut > 0 {
          parallelFor(outer, grain: Swift.max(1, (1 << 18) / rowOut)) { r in
            for o in r { memcpy(dst + o * rowOut, src + o * rowIn, rowOut) }
          }
        }
        outs.append(out)
      }
      start += s
    }
    return outs
  }

  static func slice(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let starts: [Int]
    let ends: [Int]
    var axes: [Int]
    var steps: [Int]
    if c.opset < 10, c.node.ints("starts") != nil {
      starts = c.node.ints("starts") ?? []
      ends = c.node.ints("ends") ?? []
      axes = c.node.ints("axes") ?? Array(0..<starts.count)
      steps = [Int](repeating: 1, count: starts.count)
    } else {
      starts = try c.input(1).intValues()
      ends = try c.input(2).intValues()
      axes = c.optionalInput(3)?.intValues() ?? Array(0..<starts.count)
      steps = c.optionalInput(4)?.intValues() ?? [Int](repeating: 1, count: starts.count)
    }
    guard starts.count == ends.count, axes.count == starts.count, steps.count == starts.count else {
      throw OnnxError.shape("Slice \(c.node.name): argument length mismatch")
    }
    let inStrides = contiguousStrides(x.shape)
    var outShape = x.shape
    var strides = inStrides
    var offset = 0
    for k in 0..<starts.count {
      let a = try normAxis(axes[k], x.rank, c)
      let d = x.shape[a]
      let step = steps[k]
      guard step != 0 else { throw OnnxError.shape("Slice \(c.node.name): zero step") }
      var s = starts[k]
      var e = ends[k]
      if s < 0 { s += d }
      if e < 0 { e += d }
      let len: Int
      if step > 0 {
        s = Swift.min(Swift.max(s, 0), d)
        e = Swift.min(Swift.max(e, 0), d)
        len = e > s ? (e - s + step - 1) / step : 0
      } else {
        s = Swift.min(Swift.max(s, -1), d - 1)
        e = Swift.min(Swift.max(e, -1), d - 1)
        len = s > e ? (s - e + (-step) - 1) / (-step) : 0
      }
      outShape[a] = len
      strides[a] = inStrides[a] * step
      if len > 0 { offset += s * inStrides[a] }
    }
    return materialize(x, shape: outShape, strides: strides, offset: offset)
  }

  static func gather(_ c: Context) throws -> OnnxTensor {
    let data = try c.input(0)
    let indices = try c.input(1)
    let axis = try normAxis(c.node.int("axis", 0), data.rank, c)
    let dim = data.shape[axis]
    let idx = try indices.intValues().map { i -> Int in
      let j = i < 0 ? i + dim : i
      guard j >= 0 && j < dim else {
        throw OnnxError.shape("Gather \(c.node.name): index \(i) out of range \(dim)")
      }
      return j
    }
    let outShape = Array(data.shape[0..<axis]) + indices.shape + Array(data.shape[(axis + 1)...])
    let outer = OnnxTensor.elementCount(Array(data.shape[0..<axis]))
    let inner = OnnxTensor.elementCount(Array(data.shape[(axis + 1)...]))
    if outer == 1 && idx.count == 1 {
      return view(data, shape: outShape, elementOffset: idx[0] * inner)
    }
    let out = OnnxTensor(uninitialized: outShape, dataType: data.dataType)
    let es = data.dataType.byteSize
    let block = inner * es
    let src = data.rawPointer
    let dst = out.rawPointer
    for o in 0..<outer {
      for (k, j) in idx.enumerated() {
        memcpy(dst + (o * idx.count + k) * block, src + (o * dim + j) * block, block)
      }
    }
    return out
  }

  static func transpose(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let r = x.rank
    let perm = c.node.ints("perm") ?? Array((0..<r).reversed())
    guard perm.count == r, Set(perm) == Set(0..<r) else {
      throw OnnxError.shape("Transpose \(c.node.name): bad perm \(perm) for rank \(r)")
    }
    let inStrides = contiguousStrides(x.shape)
    let outShape = perm.map { x.shape[$0] }
    let strides = perm.map { inStrides[$0] }
    // Fast path: batched 2-D transpose of the last two dims (float).
    if x.dataType == .float && r >= 2 && perm[r - 1] == r - 2 && perm[r - 2] == r - 1
      && Array(perm[0..<(r - 2)]) == Array(0..<(r - 2)) && x.shape[r - 1] > 1 && x.shape[r - 2] > 1
    {
      let rows = x.shape[r - 2]
      let cols = x.shape[r - 1]
      let batch = x.count / (rows * cols)
      let out = OnnxTensor(uninitialized: outShape, dataType: .float)
      let src = x.floatPointer
      let dst = out.floatPointer
      parallelFor(batch, grain: 1) { br in
        for b in br {
          vDSP_mtrans(
            src + b * rows * cols, 1, dst + b * rows * cols, 1, vDSP_Length(cols), vDSP_Length(rows)
          )
        }
      }
      return out
    }
    if isContiguousView(outShape, strides) { return x.reshaped(outShape) }
    return materialize(x, shape: outShape, strides: strides, offset: 0)
  }

  static func expand(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let shape = try c.input(1).intValues()
    let outShape = try broadcastShape(x.shape, shape)
    return expandTo(x, outShape)
  }

  static func tile(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let reps = try c.input(1).intValues()
    guard reps.count == x.rank else {
      throw OnnxError.shape("Tile \(c.node.name): repeats rank mismatch")
    }
    // View as (r0, d0, r1, d1, ...) with zero strides on the repeat dims.
    let inStrides = contiguousStrides(x.shape)
    var shape2: [Int] = []
    var strides2: [Int] = []
    for i in 0..<x.rank {
      shape2 += [reps[i], x.shape[i]]
      strides2 += [0, inStrides[i]]
    }
    let outShape = (0..<x.rank).map { reps[$0] * x.shape[$0] }
    let out = OnnxTensor(uninitialized: outShape, dataType: x.dataType)
    if out.count > 0 {
      stridedCopy(
        src: UnsafeRawPointer(x.rawPointer), srcStrides: strides2, shape: shape2,
        dst: out.rawPointer, elemSize: x.dataType.byteSize)
    }
    return out
  }

  static func range(_ c: Context) throws -> OnnxTensor {
    let s = try c.input(0)
    let l = try c.input(1)
    let d = try c.input(2)
    if s.dataType == .int64 {
      let start = s.int64Pointer[0], limit = l.int64Pointer[0], delta = d.int64Pointer[0]
      guard delta != 0 else { throw OnnxError.shape("Range: zero delta") }
      let n = Swift.max(0, Int((Double(limit - start) / Double(delta)).rounded(.up)))
      return OnnxTensor(shape: [n], int64s: (0..<n).map { start + Int64($0) * delta })
    }
    let start = Float(s.scalarDouble()), limit = Float(l.scalarDouble()),
      delta = Float(d.scalarDouble())
    guard delta != 0 else { throw OnnxError.shape("Range: zero delta") }
    let n = Swift.max(0, Int(((limit - start) / delta).rounded(.up)))
    return OnnxTensor(shape: [n], floats: (0..<n).map { start + Float($0) * delta })
  }

  static func pad(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let r = x.rank
    let mode = c.node.string("mode", "constant")
    var pads: [Int]
    var constantValue: Double = 0
    if c.opset < 11 {
      pads = c.node.ints("pads") ?? []
      constantValue = Double(c.node.float("value", 0))
    } else {
      pads = try c.input(1).intValues()
      if let cv = c.optionalInput(2), cv.count > 0 { constantValue = cv.scalarDouble() }
    }
    if let axesT = c.optionalInput(3) {
      let axes = try axesT.intValues().map { try normAxis($0, r, c) }
      var full = [Int](repeating: 0, count: 2 * r)
      for (k, a) in axes.enumerated() {
        full[a] = pads[k]
        full[a + r] = pads[k + axes.count]
      }
      pads = full
    }
    guard pads.count == 2 * r else {
      throw OnnxError.shape("Pad \(c.node.name): pads length \(pads.count) for rank \(r)")
    }
    let outShape = (0..<r).map { x.shape[$0] + pads[$0] + pads[$0 + r] }
    guard outShape.allSatisfy({ $0 >= 0 }) else {
      throw OnnxError.shape("Pad \(c.node.name): negative output dim")
    }
    // Per-axis index maps: output index → input index (-1 = constant).
    var maps: [[Int]] = []
    for a in 0..<r {
      let n = x.shape[a]
      var m = [Int](repeating: -1, count: outShape[a])
      for o in 0..<outShape[a] {
        var i = o - pads[a]
        if i >= 0 && i < n {
          m[o] = i
          continue
        }
        switch mode {
        case "reflect":
          if n == 1 {
            i = 0
          } else {
            let period = 2 * (n - 1)
            i = ((i % period) + period) % period
            if i >= n { i = period - i }
          }
          m[o] = i
        case "edge":
          m[o] = Swift.min(Swift.max(i, 0), n - 1)
        case "constant":
          m[o] = -1
        default:
          throw c.unsupported("Pad mode \(mode)")
        }
      }
      maps.append(m)
    }
    let out = OnnxTensor(uninitialized: outShape, dataType: x.dataType)
    if out.count == 0 { return out }
    let es = x.dataType.byteSize
    // Constant fill pattern.
    var cbytes = [UInt8](repeating: 0, count: 8)
    switch x.dataType {
    case .float:
      var v = Float(constantValue)
      memcpy(&cbytes, &v, 4)
    case .int64:
      var v = Int64(constantValue)
      memcpy(&cbytes, &v, 8)
    case .bool: cbytes[0] = constantValue != 0 ? 1 : 0
    }
    let inStrides = contiguousStrides(x.shape)
    let innerOut = outShape[r - 1]
    let lastMap = maps[r - 1]
    let outer = out.count / innerOut
    let outerShape = Array(outShape[0..<(r - 1)])
    let src = x.rawPointer
    let dst = out.rawPointer
    // Precompute the contiguous identity segment of the last axis.
    var segStart = -1
    var segLen = 0
    for o in 0..<innerOut where lastMap[o] >= 0 {
      if segStart < 0 {
        segStart = o
        segLen = 1
      } else if o == segStart + segLen && lastMap[o] == lastMap[segStart] + segLen {
        segLen += 1
      }
    }
    cbytes.withUnsafeBytes { cb in
      let cptr = cb.baseAddress!
      parallelFor(outer, grain: Swift.max(1, 4096 / Swift.max(innerOut, 1))) { range in
        for o in range {
          var rem = o
          var inOff = 0
          var isConst = false
          for d in stride(from: outerShape.count - 1, through: 0, by: -1) {
            let i = rem % outerShape[d]
            rem /= outerShape[d]
            let m = maps[d][i]
            if m < 0 { isConst = true } else { inOff += m * inStrides[d] }
          }
          let row = dst + o * innerOut * es
          if isConst {
            for k in 0..<innerOut { memcpy(row + k * es, cptr, es) }
            continue
          }
          for k in 0..<innerOut {
            if segStart >= 0 && k == segStart {
              memcpy(row + k * es, src + (inOff + lastMap[k]) * es, segLen * es)
              continue
            }
            if segStart >= 0 && k > segStart && k < segStart + segLen { continue }
            let m = lastMap[k]
            if m < 0 {
              memcpy(row + k * es, cptr, es)
            } else {
              memcpy(row + k * es, src + (inOff + m) * es, es)
            }
          }
        }
      }
    }
    return out
  }

  // MARK: - Reductions

  static func reduce(_ c: Context) throws -> OnnxTensor {
    let x = try c.input(0)
    let op = c.node.opType
    let keep = c.node.int("keepdims", 1) == 1
    var axes: [Int]
    if let a = c.optionalInput(1) {
      axes = a.intValues()
    } else if let a = c.node.ints("axes") {
      axes = a
    } else {
      axes = []
    }
    if axes.isEmpty {
      if c.node.int("noop_with_empty_axes", 0) == 1 { return x }
      axes = Array(0..<x.rank)
    }
    let red = Set(try axes.map { try normAxis($0, x.rank, c) })
    let keptAxes = (0..<x.rank).filter { !red.contains($0) }
    let redAxes = (0..<x.rank).filter { red.contains($0) }
    let outShape =
      keep ? (0..<x.rank).map { red.contains($0) ? 1 : x.shape[$0] } : keptAxes.map { x.shape[$0] }
    // Bring reduced axes to the end (zero-copy when already trailing).
    let perm = keptAxes + redAxes
    let inStrides = contiguousStrides(x.shape)
    let permShape = perm.map { x.shape[$0] }
    let src = materialize(x, shape: permShape, strides: perm.map { inStrides[$0] }, offset: 0)
    let rows = OnnxTensor.elementCount(keptAxes.map { x.shape[$0] })
    let cols = OnnxTensor.elementCount(redAxes.map { x.shape[$0] })
    if x.dataType == .int64 {
      let out = OnnxTensor(uninitialized: outShape, dataType: .int64)
      let p = src.int64Pointer
      let q = out.int64Pointer
      for rr in 0..<rows {
        var acc: Int64
        switch op {
        case "ReduceProd": acc = 1
        case "ReduceMax": acc = Int64.min
        case "ReduceMin": acc = Int64.max
        default: acc = 0
        }
        for k in 0..<cols {
          let v = p[rr * cols + k]
          switch op {
          case "ReduceProd": acc = acc &* v
          case "ReduceMax": acc = Swift.max(acc, v)
          case "ReduceMin": acc = Swift.min(acc, v)
          default: acc = acc &+ v
          }
        }
        if op == "ReduceMean" { acc = cols > 0 ? acc / Int64(cols) : 0 }
        q[rr] = acc
      }
      return out
    }
    guard x.dataType == .float else { throw c.unsupported("\(x.dataType) reduction") }
    let out = OnnxTensor(uninitialized: outShape, dataType: .float)
    let p = src.floatPointer
    let q = out.floatPointer
    parallelFor(rows, grain: Swift.max(1, (1 << 16) / Swift.max(cols, 1))) { range in
      for rr in range {
        let row = p + rr * cols
        switch op {
        case "ReduceMax":
          var v: Float = -.infinity
          vDSP_maxv(row, 1, &v, vDSP_Length(cols))
          q[rr] = v
        case "ReduceMin":
          var v: Float = .infinity
          vDSP_minv(row, 1, &v, vDSP_Length(cols))
          q[rr] = v
        case "ReduceProd":
          var acc: Double = 1
          for k in 0..<cols { acc *= Double(row[k]) }
          q[rr] = Float(acc)
        default:
          let s = sumDouble(row, cols)
          q[rr] = Float(op == "ReduceMean" ? (cols > 0 ? s / Double(cols) : 0) : s)
        }
      }
    }
    return out
  }

  /// Sum with Double accumulation of float chunks (accurate for very long rows).
  static func sumDouble(_ p: UnsafePointer<Float>, _ n: Int) -> Double {
    var acc: Double = 0
    var i = 0
    while i < n {
      let len = Swift.min(4096, n - i)
      var s: Float = 0
      vDSP_sve(p + i, 1, &s, vDSP_Length(len))
      acc += Double(s)
      i += len
    }
    return acc
  }

  /// Mean and (population) variance with Double accumulation, two-pass.
  static func meanVar(_ p: UnsafePointer<Float>, _ n: Int) -> (Double, Double) {
    guard n > 0 else { return (0, 0) }
    let mean = sumDouble(p, n) / Double(n)
    var acc: Double = 0
    var negMean = Float(-mean)
    withUnsafeTemporaryAllocation(of: Float.self, capacity: Swift.min(4096, n)) { b in
      var i = 0
      while i < n {
        let len = Swift.min(4096, n - i)
        vDSP_vsadd(p + i, 1, &negMean, b.baseAddress!, 1, vDSP_Length(len))
        var s: Float = 0
        vDSP_svesq(b.baseAddress!, 1, &s, vDSP_Length(len))
        acc += Double(s)
        i += len
      }
    }
    return (mean, acc / Double(n))
  }

  // MARK: - Normalization / softmax

  static func softmaxRows(
    _ src: UnsafeMutablePointer<Float>, _ dst: UnsafeMutablePointer<Float>, rows: Int, cols: Int
  ) {
    parallelFor(rows, grain: Swift.max(1, (1 << 14) / Swift.max(cols, 1))) { range in
      for r in range {
        softmaxRow(src + r * cols, dst + r * cols, cols)
      }
    }
  }

  @inline(__always)
  static func softmaxRow(
    _ s: UnsafeMutablePointer<Float>, _ d: UnsafeMutablePointer<Float>, _ n: Int
  ) {
    let len = vDSP_Length(n)
    var mx: Float = 0
    vDSP_maxv(s, 1, &mx, len)
    var neg = -mx
    vDSP_vsadd(s, 1, &neg, d, 1, len)
    var cnt = Int32(n)
    vvexpf(d, d, &cnt)
    var sum: Float = 0
    vDSP_sve(d, 1, &sum, len)
    var inv = 1 / sum
    vDSP_vsmul(d, 1, &inv, d, 1, len)
  }

  static func softmax(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    let r = x.rank
    if r == 0 { return OnnxTensor(shape: [], floats: [1]) }
    let axis = try normAxis(c.node.int("axis", c.opset >= 13 ? -1 : 1), r, c)
    if c.opset < 13 || axis == r - 1 {
      let cols = OnnxTensor.elementCount(Array(x.shape[axis...]))
      let rows = x.count / Swift.max(cols, 1)
      let out = c.output(x.shape, .float, reuseFrom: [0])
      softmaxRows(x.floatPointer, out.floatPointer, rows: rows, cols: cols)
      return out
    }
    // Move axis last, softmax, move back.
    var perm = Array(0..<r)
    perm.remove(at: axis)
    perm.append(axis)
    let inStrides = contiguousStrides(x.shape)
    let tShape = perm.map { x.shape[$0] }
    let t = materialize(x, shape: tShape, strides: perm.map { inStrides[$0] }, offset: 0)
    let tmp = OnnxTensor(uninitialized: tShape, dataType: .float)
    let cols = x.shape[axis]
    softmaxRows(t.floatPointer, tmp.floatPointer, rows: x.count / Swift.max(cols, 1), cols: cols)
    var inv = [Int](repeating: 0, count: r)
    for (i, p) in perm.enumerated() { inv[p] = i }
    let ts = contiguousStrides(tShape)
    return materialize(tmp, shape: x.shape, strides: inv.map { ts[$0] }, offset: 0)
  }

  static func layerNorm(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    let scale = try c.floatInput(1)
    let bias = c.optionalInput(2)
    let axis = try normAxis(c.node.int("axis", -1), x.rank, c)
    let eps = Double(c.node.float("epsilon", 1e-5))
    let cols = OnnxTensor.elementCount(Array(x.shape[axis...]))
    let rows = x.count / Swift.max(cols, 1)
    guard scale.count == cols || scale.count == 1,
      bias == nil || bias!.count == cols || bias!.count == 1
    else {
      throw c.unsupported("LayerNormalization scale/bias broadcast \(scale.shape)")
    }
    let out = c.output(x.shape, .float, reuseFrom: [0])
    let src = x.floatPointer
    let dst = out.floatPointer
    let g = scale.floatPointer
    let gScalar = scale.count == 1
    let b = bias?.floatPointer
    let bScalar = bias?.count == 1
    parallelFor(rows, grain: Swift.max(1, (1 << 14) / Swift.max(cols, 1))) { range in
      for r in range {
        let s = src + r * cols
        let d = dst + r * cols
        let (mean, variance) = meanVar(s, cols)
        var m = Float(-mean)
        var inv = Float(1 / (variance + eps).squareRoot())
        let len = vDSP_Length(cols)
        vDSP_vsadd(s, 1, &m, d, 1, len)
        vDSP_vsmul(d, 1, &inv, d, 1, len)
        if gScalar {
          var gv = g[0]
          vDSP_vsmul(d, 1, &gv, d, 1, len)
        } else {
          vDSP_vmul(d, 1, g, 1, d, 1, len)
        }
        if let b = b {
          if bScalar {
            var bv = b[0]
            vDSP_vsadd(d, 1, &bv, d, 1, len)
          } else {
            vDSP_vadd(d, 1, b, 1, d, 1, len)
          }
        }
      }
    }
    return out
  }

  static func instanceNorm(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    let scale = try c.floatInput(1)
    let bias = try c.floatInput(2)
    guard x.rank >= 2 else { throw OnnxError.shape("InstanceNormalization: rank < 2") }
    let eps = Double(c.node.float("epsilon", 1e-5))
    let n = x.shape[0]
    let ch = x.shape[1]
    guard scale.count == ch, bias.count == ch else {
      throw OnnxError.shape("InstanceNormalization \(c.node.name): scale/bias size != channels")
    }
    let spatial = x.count / Swift.max(n * ch, 1)
    let out = c.output(x.shape, .float, reuseFrom: [0])
    let src = x.floatPointer
    let dst = out.floatPointer
    let g = scale.floatPointer
    let b = bias.floatPointer
    let instances = n * ch
    let normalizeInstance: (Int) -> Void = { i in
      let s = src + i * spatial
      let d = dst + i * spatial
      let (mean, variance) = largeMeanVar(s, spatial)
      let inv = 1 / (variance + eps).squareRoot()
      var a = Float(Double(g[i % ch]) * inv)
      var bb = Float(Double(b[i % ch]) - mean * Double(g[i % ch]) * inv)
      // Parallelize huge instances internally.
      let chunk = 1 << 16
      parallelFor((spatial + chunk - 1) / chunk, grain: 4) { r in
        for k in r {
          let st = k * chunk
          vDSP_vsmsa(s + st, 1, &a, &bb, d + st, 1, vDSP_Length(Swift.min(chunk, spatial - st)))
        }
      }
    }
    if spatial >= (1 << 18) {
      for i in 0..<instances { normalizeInstance(i) }
    } else {
      parallelFor(instances, grain: Swift.max(1, (1 << 16) / Swift.max(spatial, 1))) { r in
        for i in r { normalizeInstance(i) }
      }
    }
    return out
  }

  /// meanVar parallelized over chunks for very long vectors.
  static func largeMeanVar(_ p: UnsafePointer<Float>, _ n: Int) -> (Double, Double) {
    if n < (1 << 18) { return meanVar(p, n) }
    let chunk = 1 << 16
    let k = (n + chunk - 1) / chunk
    var sums = [Double](repeating: 0, count: k)
    sums.withUnsafeMutableBufferPointer { sp in
      let sb = sp.baseAddress!
      parallelFor(k, grain: 1) { r in
        for j in r { sb[j] = sumDouble(p + j * chunk, Swift.min(chunk, n - j * chunk)) }
      }
    }
    let mean = sums.reduce(0, +) / Double(n)
    var sq = [Double](repeating: 0, count: k)
    sq.withUnsafeMutableBufferPointer { sp in
      let sb = sp.baseAddress!
      parallelFor(k, grain: 1) { r in
        var buf = [Float](repeating: 0, count: chunk)
        var negMean = Float(-mean)
        buf.withUnsafeMutableBufferPointer { b in
          for j in r {
            let len = Swift.min(chunk, n - j * chunk)
            vDSP_vsadd(p + j * chunk, 1, &negMean, b.baseAddress!, 1, vDSP_Length(len))
            var s: Float = 0
            vDSP_svesq(b.baseAddress!, 1, &s, vDSP_Length(len))
            sb[j] = Double(s)
          }
        }
      }
    }
    return (mean, sq.reduce(0, +) / Double(n))
  }

  // MARK: - GEMM family

  /// Row-major C[M,N] = alpha * op(A) * op(B) + beta * C.
  @inline(__always)
  static func sgemm(
    transA: Bool, transB: Bool, m: Int, n: Int, k: Int, alpha: Float,
    a: UnsafePointer<Float>, lda: Int, b: UnsafePointer<Float>, ldb: Int,
    beta: Float, c: UnsafeMutablePointer<Float>, ldc: Int
  ) {
    if m == 0 || n == 0 { return }
    if k == 0 {
      if beta == 0 {
        for i in 0..<m { memset(c + i * ldc, 0, n * 4) }
      }
      return
    }
    cblas_sgemm(
      CblasRowMajor, transA ? CblasTrans : CblasNoTrans, transB ? CblasTrans : CblasNoTrans,
      Int32(m), Int32(n), Int32(k), alpha, a, Int32(lda), b, Int32(ldb), beta, c, Int32(ldc))
  }

  static func matmul(_ c: Context) throws -> OnnxTensor {
    let a0 = try c.floatInput(0)
    let b0 = try c.floatInput(1)
    return try matmulTensors(a0, b0, name: c.node.name)
  }

  static func matmulTensors(_ a0: OnnxTensor, _ b0: OnnxTensor, name: String) throws -> OnnxTensor {
    let aShape = a0.rank == 1 ? [1, a0.shape[0]] : a0.shape
    let bShape = b0.rank == 1 ? [b0.shape[0], 1] : b0.shape
    guard aShape.count >= 2, bShape.count >= 2 else {
      throw OnnxError.shape("MatMul \(name): rank 0 input")
    }
    let m = aShape[aShape.count - 2]
    let k = aShape[aShape.count - 1]
    let k2 = bShape[bShape.count - 2]
    let n = bShape[bShape.count - 1]
    guard k == k2 else { throw OnnxError.shape("MatMul \(name): \(a0.shape) x \(b0.shape)") }
    let aBatch = Array(aShape[0..<(aShape.count - 2)])
    let bBatch = Array(bShape[0..<(bShape.count - 2)])
    let batch = try broadcastShape(aBatch, bBatch)
    var outShape = batch + [m, n]
    let out = OnnxTensor(uninitialized: outShape, dataType: .float)
    let pa = a0.floatPointer
    let pb = b0.floatPointer
    let po = out.floatPointer
    let nb = OnnxTensor.elementCount(batch)
    let bBatchCount = OnnxTensor.elementCount(bBatch)
    if bBatchCount == 1 && OnnxTensor.elementCount(aBatch) == nb {
      // B is a single matrix: fold A's batch into M.
      sgemm(
        transA: false, transB: false, m: nb * m, n: n, k: k, alpha: 1, a: pa, lda: k, b: pb, ldb: n,
        beta: 0, c: po, ldc: n)
    } else {
      let sA = broadcastStrides(aBatch, to: batch)
      let sB = broadcastStrides(bBatch, to: batch)
      let work = m * n * k
      let body: (Int) -> Void = { bi in
        var rem = bi
        var offA = 0
        var offB = 0
        for d in stride(from: batch.count - 1, through: 0, by: -1) {
          let i = rem % batch[d]
          rem /= batch[d]
          offA += i * sA[d]
          offB += i * sB[d]
        }
        sgemm(
          transA: false, transB: false, m: m, n: n, k: k, alpha: 1, a: pa + offA * m * k, lda: k,
          b: pb + offB * k * n, ldb: n, beta: 0, c: po + bi * m * n, ldc: n)
      }
      if work < (1 << 22) && nb > 1 {
        parallelFor(nb, grain: 1) { r in for bi in r { body(bi) } }
      } else {
        for bi in 0..<nb { body(bi) }
      }
    }
    if a0.rank == 1 { outShape.remove(at: outShape.count - 2) }
    if b0.rank == 1 { outShape.removeLast() }
    return out.reshaped(outShape)
  }

  static func gemm(_ c: Context) throws -> OnnxTensor {
    let a = try c.floatInput(0)
    let b = try c.floatInput(1)
    let cc = c.optionalInput(2)
    let transA = c.node.int("transA", 0) == 1
    let transB = c.node.int("transB", 0) == 1
    let alpha = c.node.float("alpha", 1)
    let beta = c.node.float("beta", 1)
    guard a.rank == 2, b.rank == 2 else {
      throw OnnxError.shape("Gemm \(c.node.name): inputs must be 2-D")
    }
    let m = transA ? a.shape[1] : a.shape[0]
    let k = transA ? a.shape[0] : a.shape[1]
    let n = transB ? b.shape[0] : b.shape[1]
    let kb = transB ? b.shape[1] : b.shape[0]
    guard k == kb else { throw OnnxError.shape("Gemm \(c.node.name): \(a.shape) x \(b.shape)") }
    let out = OnnxTensor(uninitialized: [m, n], dataType: .float)
    var betaEff: Float = 0
    if let cc = cc, beta != 0 {
      guard cc.dataType == .float else { throw OnnxError.type("Gemm C must be float") }
      let e = expandTo(cc, try broadcastShape(cc.shape, [m, n]))
      guard e.shape == [m, n] else {
        throw OnnxError.shape("Gemm \(c.node.name): C \(cc.shape) not broadcastable")
      }
      memcpy(out.rawPointer, e.rawPointer, m * n * 4)
      betaEff = beta
    }
    sgemm(
      transA: transA, transB: transB, m: m, n: n, k: k, alpha: alpha, a: a.floatPointer,
      lda: a.shape[1],
      b: b.floatPointer, ldb: b.shape[1], beta: betaEff, c: out.floatPointer, ldc: n)
    return out
  }

  // MARK: - Convolution

  struct ConvGeometry {
    var n = 0, cin = 0, h = 0, w = 0
    var cout = 0, kh = 0, kw = 0
    var oh = 0, ow = 0
    var sh = 1, sw = 1, dh = 1, dw = 1
    var padT = 0, padL = 0, padB = 0, padR = 0
    var group = 1
    var is1D = false
  }

  /// Reads kernel/stride/dilation/pad attributes for a 1-D or 2-D conv.
  static func convAttrs(_ c: Context, spatial: Int, kernel: [Int]) throws -> (
    strides: [Int], dil: [Int], pads: [Int]
  ) {
    let strides = c.node.ints("strides") ?? [Int](repeating: 1, count: spatial)
    let dil = c.node.ints("dilations") ?? [Int](repeating: 1, count: spatial)
    var pads = c.node.ints("pads") ?? [Int](repeating: 0, count: 2 * spatial)
    let autoPad = c.node.string("auto_pad", "NOTSET")
    if autoPad != "NOTSET" && autoPad != "VALID" {
      throw c.unsupported("auto_pad \(autoPad)")
    }
    if autoPad == "VALID" { pads = [Int](repeating: 0, count: 2 * spatial) }
    guard strides.count == spatial, dil.count == spatial, pads.count == 2 * spatial else {
      throw OnnxError.shape("\(c.node.opType) \(c.node.name): attribute rank mismatch")
    }
    return (strides, dil, pads)
  }

  static func conv(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    let wt = try c.floatInput(1)
    let bias = c.optionalInput(2)
    let spatial = x.rank - 2
    guard spatial == 1 || spatial == 2, wt.rank == x.rank else {
      throw c.unsupported("only 1-D/2-D Conv supported (input rank \(x.rank))")
    }
    let kernel = c.node.ints("kernel_shape") ?? Array(wt.shape[2...])
    let (strides, dil, pads) = try convAttrs(c, spatial: spatial, kernel: kernel)
    var g = ConvGeometry()
    g.group = c.node.int("group", 1)
    g.n = x.shape[0]
    g.cin = x.shape[1]
    g.cout = wt.shape[0]
    g.is1D = spatial == 1
    if spatial == 1 {
      g.h = 1; g.w = x.shape[2]; g.kh = 1; g.kw = kernel[0]
      g.sh = 1; g.sw = strides[0]; g.dh = 1; g.dw = dil[0]
      g.padT = 0; g.padB = 0; g.padL = pads[0]; g.padR = pads[1]
    } else {
      g.h = x.shape[2]; g.w = x.shape[3]; g.kh = kernel[0]; g.kw = kernel[1]
      g.sh = strides[0]; g.sw = strides[1]; g.dh = dil[0]; g.dw = dil[1]
      g.padT = pads[0]; g.padL = pads[1]; g.padB = pads[2]; g.padR = pads[3]
    }
    guard g.cin % g.group == 0, g.cout % g.group == 0, wt.shape[1] == g.cin / g.group else {
      throw OnnxError.shape(
        "Conv \(c.node.name): channel/group mismatch x\(x.shape) w\(wt.shape) group \(g.group)")
    }
    g.oh = (g.h + g.padT + g.padB - g.dh * (g.kh - 1) - 1) / g.sh + 1
    g.ow = (g.w + g.padL + g.padR - g.dw * (g.kw - 1) - 1) / g.sw + 1
    guard g.oh > 0, g.ow > 0 else { throw OnnxError.shape("Conv \(c.node.name): empty output") }
    let outShape = spatial == 1 ? [g.n, g.cout, g.ow] : [g.n, g.cout, g.oh, g.ow]
    let out = OnnxTensor(uninitialized: outShape, dataType: .float)
    let cinG = g.cin / g.group
    let coutG = g.cout / g.group
    let kSize = cinG * g.kh * g.kw
    let outHW = g.oh * g.ow
    let inHW = g.h * g.w
    let px = x.floatPointer
    let pw = wt.floatPointer
    let po = out.floatPointer
    let pointwise =
      g.kh == 1 && g.kw == 1 && g.sh == 1 && g.sw == 1 && g.padT == 0 && g.padL == 0
      && g.padB == 0 && g.padR == 0
    // Column chunking bounds the im2col scratch to ~8 MB.
    let maxCols = Swift.max(64, (2 << 20) / Swift.max(kSize, 1))
    let geom = g
    let runImage: (Int, UnsafeMutablePointer<Float>?) -> Void = { ni, scratch in
      for gi in 0..<geom.group {
        let xImg = px + (ni * geom.cin + gi * cinG) * inHW
        let wG = pw + gi * coutG * kSize
        let yImg = po + (ni * geom.cout + gi * coutG) * outHW
        if pointwise {
          sgemm(
            transA: false, transB: false, m: coutG, n: outHW, k: cinG, alpha: 1, a: wG, lda: kSize,
            b: xImg, ldb: inHW, beta: 0, c: yImg, ldc: outHW)
          continue
        }
        var col0 = 0
        while col0 < outHW {
          let cols = Swift.min(maxCols, outHW - col0)
          im2col(geom, xImg, cinG, col0, cols, scratch!)
          sgemm(
            transA: false, transB: false, m: coutG, n: cols, k: kSize, alpha: 1, a: wG, lda: kSize,
            b: scratch!, ldb: cols, beta: 0, c: yImg + col0, ldc: outHW)
          col0 += cols
        }
      }
    }
    let scratchCount = pointwise ? 0 : kSize * Swift.min(maxCols, outHW)
    if g.n > 1 && coutG * kSize * outHW < (1 << 24) {
      // Many small images (e.g. the per-frequency DConv branch): parallel over batch.
      parallelFor(g.n, grain: 1) { r in
        let scratch =
          scratchCount > 0 ? UnsafeMutablePointer<Float>.allocate(capacity: scratchCount) : nil
        defer { scratch?.deallocate() }
        for ni in r { runImage(ni, scratch) }
      }
    } else {
      let scratch =
        scratchCount > 0 ? UnsafeMutablePointer<Float>.allocate(capacity: scratchCount) : nil
      defer { scratch?.deallocate() }
      for ni in 0..<g.n { runImage(ni, scratch) }
    }
    if let bias = bias {
      try addChannelBias(po, bias, n: g.n, ch: g.cout, spatial: outHW, name: c.node.name)
    }
    return out
  }

  /// Fills col[kSize, cols] for output positions [col0, col0+cols).
  static func im2col(
    _ g: ConvGeometry, _ x: UnsafePointer<Float>, _ cinG: Int, _ col0: Int, _ cols: Int,
    _ col: UnsafeMutablePointer<Float>
  ) {
    let rowsTotal = cinG * g.kh * g.kw
    let inHW = g.h * g.w
    parallelFor(rowsTotal, grain: Swift.max(1, (1 << 15) / Swift.max(cols, 1))) { range in
      for row in range {
        let kw = row % g.kw
        let kh = (row / g.kw) % g.kh
        let ci = row / (g.kw * g.kh)
        let dstRow = col + row * cols
        let src = x + ci * inHW
        var p = 0
        while p < cols {
          let pos = col0 + p
          let oh = pos / g.ow
          let ow0 = pos % g.ow
          let run = Swift.min(g.ow - ow0, cols - p)  // stay within one output row
          let ih = oh * g.sh - g.padT + kh * g.dh
          let d = dstRow + p
          if ih < 0 || ih >= g.h {
            memset(d, 0, run * 4)
          } else {
            let srcRow = src + ih * g.w
            // iw = ow * sw - padL + kw * dw ; valid ow range:
            let base = kw * g.dw - g.padL
            var lo = 0
            if base < 0 { lo = (-base + g.sw - 1) / g.sw }
            var hi = g.ow  // exclusive
            let lastValid = g.w - 1 - base
            hi = lastValid < 0 ? 0 : Swift.min(hi, lastValid / g.sw + 1)
            let a = Swift.max(ow0, lo)
            let b = Swift.min(ow0 + run, hi)
            if a >= b {
              memset(d, 0, run * 4)
            } else {
              if a > ow0 { memset(d, 0, (a - ow0) * 4) }
              if g.sw == 1 {
                memcpy(d + (a - ow0), srcRow + (a + base), (b - a) * 4)
              } else {
                let s0 = srcRow + (a * g.sw + base)
                let dd = d + (a - ow0)
                for i in 0..<(b - a) { dd[i] = s0[i * g.sw] }
              }
              if b < ow0 + run { memset(d + (b - ow0), 0, (ow0 + run - b) * 4) }
            }
          }
          p += run
        }
      }
    }
  }

  static func addChannelBias(
    _ y: UnsafeMutablePointer<Float>, _ bias: OnnxTensor, n: Int, ch: Int, spatial: Int,
    name: String
  ) throws {
    guard bias.dataType == .float, bias.count == ch else {
      throw OnnxError.shape("\(name): bias size \(bias.count) != \(ch)")
    }
    let pb = bias.floatPointer
    parallelFor(n * ch, grain: Swift.max(1, (1 << 16) / Swift.max(spatial, 1))) { r in
      for i in r {
        var b = pb[i % ch]
        let p = y + i * spatial
        vDSP_vsadd(p, 1, &b, p, 1, vDSP_Length(spatial))
      }
    }
  }

  static func convTranspose(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    let wt = try c.floatInput(1)
    let bias = c.optionalInput(2)
    let spatial = x.rank - 2
    guard spatial == 1 || spatial == 2, wt.rank == x.rank else {
      throw c.unsupported("only 1-D/2-D ConvTranspose supported (input rank \(x.rank))")
    }
    if c.node.ints("output_shape") != nil { throw c.unsupported("output_shape attribute") }
    let kernel = c.node.ints("kernel_shape") ?? Array(wt.shape[2...])
    let (strides, dil, pads) = try convAttrs(c, spatial: spatial, kernel: kernel)
    let outPad = c.node.ints("output_padding") ?? [Int](repeating: 0, count: spatial)
    var g = ConvGeometry()
    g.group = c.node.int("group", 1)
    g.n = x.shape[0]
    g.cin = x.shape[1]
    g.cout = wt.shape[1] * g.group
    var opH = 0, opW = 0
    if spatial == 1 {
      g.h = 1; g.w = x.shape[2]; g.kh = 1; g.kw = kernel[0]
      g.sh = 1; g.sw = strides[0]; g.dh = 1; g.dw = dil[0]
      g.padL = pads[0]; g.padR = pads[1]
      opW = outPad[0]
    } else {
      g.h = x.shape[2]; g.w = x.shape[3]; g.kh = kernel[0]; g.kw = kernel[1]
      g.sh = strides[0]; g.sw = strides[1]; g.dh = dil[0]; g.dw = dil[1]
      g.padT = pads[0]; g.padL = pads[1]; g.padB = pads[2]; g.padR = pads[3]
      opH = outPad[0]; opW = outPad[1]
    }
    guard wt.shape[0] == g.cin, g.cin % g.group == 0 else {
      throw OnnxError.shape("ConvTranspose \(c.node.name): weight \(wt.shape) vs input \(x.shape)")
    }
    // Full (unpadded) output, then crop pads.
    let fullH = (g.h - 1) * g.sh + g.dh * (g.kh - 1) + 1 + opH
    let fullW = (g.w - 1) * g.sw + g.dw * (g.kw - 1) + 1 + opW
    if let axes = c.node.ints("__crop_axes"), let starts = c.node.ints("__crop_starts"),
      let ends = c.node.ints("__crop_ends")
    {
      // Fused trailing Slice (step 1): crop == extra begin/end padding.
      for (k, a) in axes.enumerated() {
        let isH = spatial == 2 && a == 2
        let full = isH ? fullH : fullW
        var s = starts[k] < 0 ? starts[k] + full : starts[k]
        var e = ends[k] < 0 ? ends[k] + full : ends[k]
        s = Swift.min(Swift.max(s, 0), full)
        e = Swift.min(Swift.max(e, s), full)
        if isH {
          g.padT = s
          g.padB = full - e
        } else {
          g.padL = s
          g.padR = full - e
        }
      }
    }
    g.oh = fullH - g.padT - g.padB
    g.ow = fullW - g.padL - g.padR
    guard g.oh > 0, g.ow > 0 else {
      throw OnnxError.shape("ConvTranspose \(c.node.name): empty output")
    }
    let outShape = spatial == 1 ? [g.n, g.cout, g.ow] : [g.n, g.cout, g.oh, g.ow]
    let out = OnnxTensor.zeros(outShape, .float)
    let cinG = g.cin / g.group
    let coutG = g.cout / g.group
    let kk = g.kh * g.kw
    let rowsCol = coutG * kk
    let inHW = g.h * g.w
    let outHW = g.oh * g.ow
    let maxCols = Swift.max(64, (2 << 20) / Swift.max(rowsCol, 1))
    let scratch = UnsafeMutablePointer<Float>.allocate(capacity: rowsCol * Swift.min(maxCols, inHW))
    defer { scratch.deallocate() }
    let px = x.floatPointer
    let pw = wt.floatPointer
    let po = out.floatPointer
    let geom = g
    for ni in 0..<g.n {
      for gi in 0..<g.group {
        let xImg = px + (ni * g.cin + gi * cinG) * inHW
        // weight [Cin, CoutG, kh, kw] → group slice rows gi*cinG ..< (gi+1)*cinG, as [cinG, rowsCol]
        let wG = pw + gi * cinG * rowsCol
        let yImg = po + (ni * g.cout + gi * coutG) * outHW
        var col0 = 0
        while col0 < inHW {
          let cols = Swift.min(maxCols, inHW - col0)
          // col[rowsCol, cols] = W^T[rowsCol, cinG] * X[cinG, cols]
          sgemm(
            transA: true, transB: false, m: rowsCol, n: cols, k: cinG, alpha: 1, a: wG,
            lda: rowsCol,
            b: xImg + col0, ldb: inHW, beta: 0, c: scratch, ldc: cols)
          col2im(geom, scratch, coutG, col0, cols, yImg)
          col0 += cols
        }
      }
    }
    if let bias = bias {
      try addChannelBias(po, bias, n: g.n, ch: g.cout, spatial: outHW, name: c.node.name)
    }
    return out
  }

  /// Scatter-adds col[coutG*kh*kw, cols] (input positions [col0, col0+cols)) into y.
  static func col2im(
    _ g: ConvGeometry, _ col: UnsafeMutablePointer<Float>, _ coutG: Int, _ col0: Int, _ cols: Int,
    _ y: UnsafeMutablePointer<Float>
  ) {
    let kk = g.kh * g.kw
    let outHW = g.oh * g.ow
    // Parallel over output channels: no write conflicts between channels.
    parallelFor(coutG, grain: 1) { range in
      for co in range {
        let yc = y + co * outHW
        for k in 0..<kk {
          let kh = k / g.kw
          let kw = k % g.kw
          let src = col + (co * kk + k) * cols
          var p = 0
          while p < cols {
            let pos = col0 + p
            let ih = pos / g.w
            let iw0 = pos % g.w
            let run = Swift.min(g.w - iw0, cols - p)
            let oh = ih * g.sh - g.padT + kh * g.dh
            if oh >= 0 && oh < g.oh {
              let yRow = yc + oh * g.ow
              let base = kw * g.dw - g.padL
              let s = src + p
              if g.sw == 1 {
                let a = Swift.max(iw0, -base)
                let b = Swift.min(iw0 + run, g.ow - base)
                if a < b {
                  vDSP_vadd(
                    yRow + (a + base), 1, s + (a - iw0), 1, yRow + (a + base), 1, vDSP_Length(b - a)
                  )
                }
              } else {
                for i in 0..<run {
                  let ow = (iw0 + i) * g.sw + base
                  if ow >= 0 && ow < g.ow { yRow[ow] += s[i] }
                }
              }
            }
            p += run
          }
        }
      }
    }
  }

  // MARK: - Fused attention

  /// out = softmax(A · B, axis = -1) · V without materializing the [.., M, N]
  /// score tensor: processed in row blocks per batch matrix.
  static func fusedAttention(_ c: Context) throws -> OnnxTensor {
    let a = try c.floatInput(0)
    let b = try c.floatInput(1)
    let v = try c.floatInput(2)
    let r = a.rank
    let shapesOK =
      r >= 2 && b.rank == r && v.rank == r
      && Array(a.shape[0..<(r - 2)]) == Array(b.shape[0..<(r - 2)])
      && Array(a.shape[0..<(r - 2)]) == Array(v.shape[0..<(r - 2)])
      && a.shape[r - 1] == b.shape[r - 2] && b.shape[r - 1] == v.shape[r - 2]
    if !shapesOK {
      // Generic (unfused) fallback.
      let s = try matmulTensors(a, b, name: c.node.name)
      let p = OnnxTensor(uninitialized: s.shape, dataType: .float)
      let cols = s.shape.last ?? 1
      softmaxRows(s.floatPointer, p.floatPointer, rows: s.count / Swift.max(cols, 1), cols: cols)
      return try matmulTensors(p, v, name: c.node.name)
    }
    let m = a.shape[r - 2]
    let d = a.shape[r - 1]
    let n = b.shape[r - 1]
    let dv = v.shape[r - 1]
    let batch = OnnxTensor.elementCount(Array(a.shape[0..<(r - 2)]))
    let out = OnnxTensor(uninitialized: Array(a.shape[0..<(r - 2)]) + [m, dv], dataType: .float)
    let block = Swift.max(16, Swift.min(m, (1 << 18) / Swift.max(n, 1)))  // ≤ 1 MB scores per task
    let blocksPerBatch = (m + block - 1) / block
    let pa = a.floatPointer
    let pb = b.floatPointer
    let pv = v.floatPointer
    let po = out.floatPointer
    parallelFor(batch * blocksPerBatch, grain: 1) { range in
      let scores = UnsafeMutablePointer<Float>.allocate(capacity: block * n)
      defer { scores.deallocate() }
      for t in range {
        let bi = t / blocksPerBatch
        let r0 = (t % blocksPerBatch) * block
        let rows = Swift.min(block, m - r0)
        sgemm(
          transA: false, transB: false, m: rows, n: n, k: d, alpha: 1, a: pa + (bi * m + r0) * d,
          lda: d,
          b: pb + bi * d * n, ldb: n, beta: 0, c: scores, ldc: n)
        for i in 0..<rows { softmaxRow(scores + i * n, scores + i * n, n) }
        sgemm(
          transA: false, transB: false, m: rows, n: dv, k: n, alpha: 1, a: scores, lda: n,
          b: pv + bi * n * dv, ldb: dv, beta: 0, c: po + (bi * m + r0) * dv, ldc: dv)
      }
    }
    return out
  }

  // MARK: - Fused GELU / GLU

  /// out = x * 0.5 * (1 + erf(x / divisor)) in one pass (in place when x is dead).
  static func fusedGelu(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    var divisor = c.node.float("divisor", 1.4142135)
    let out = c.output(x.shape, .float, reuseFrom: [0])
    let n = x.count
    let src = x.floatPointer
    let dst = out.floatPointer
    let chunk = 1 << 14
    parallelFor((n + chunk - 1) / chunk, grain: 2) { r in
      withUnsafeTemporaryAllocation(of: Float.self, capacity: chunk) { tb in
        let tmp = tb.baseAddress!
        var one: Float = 1
        var half: Float = 0.5
        for k in r {
          let s = k * chunk
          let len = Swift.min(chunk, n - s)
          let l = vDSP_Length(len)
          vDSP_vsdiv(src + s, 1, &divisor, tmp, 1, l)
          for i in 0..<len { tmp[i] = erff(tmp[i]) }
          vDSP_vsadd(tmp, 1, &one, tmp, 1, l)
          vDSP_vmul(src + s, 1, tmp, 1, dst + s, 1, l)
          vDSP_vsmul(dst + s, 1, &half, dst + s, 1, l)
        }
      }
    }
    return out
  }

  /// GLU: out = a * sigmoid(b) where (a, b) = Split(x, 2 equal halves, axis).
  static func fusedGlu(_ c: Context) throws -> OnnxTensor {
    let x = try c.floatInput(0)
    let axis = try normAxis(c.node.int("axis", 0), x.rank, c)
    let dim = x.shape[axis]
    guard dim % 2 == 0 else { throw OnnxError.shape("GLU \(c.node.name): odd split dim \(dim)") }
    let half = dim / 2
    let outer = OnnxTensor.elementCount(Array(x.shape[0..<axis]))
    let inner = OnnxTensor.elementCount(Array(x.shape[(axis + 1)...]))
    var outShape = x.shape
    outShape[axis] = half
    let out = OnnxTensor(uninitialized: outShape, dataType: .float)
    let blk = half * inner
    if blk == 0 { return out }
    let chunk = 1 << 14
    let perBlock = (blk + chunk - 1) / chunk
    let src = x.floatPointer
    let dst = out.floatPointer
    parallelFor(outer * perBlock, grain: 4) { r in
      var one: Float = 1
      for t in r {
        let o = t / perBlock
        let s = (t % perBlock) * chunk
        let len = Swift.min(chunk, blk - s)
        let l = vDSP_Length(len)
        var cnt = Int32(len)
        let a = src + o * 2 * blk + s
        let b = a + blk
        let d = dst + o * blk + s
        vDSP_vneg(b, 1, d, 1, l)
        vvexpf(d, d, &cnt)
        vDSP_vsadd(d, 1, &one, d, 1, l)
        vvrecf(d, d, &cnt)
        vDSP_vmul(a, 1, d, 1, d, 1, l)
      }
    }
    return out
  }
}
