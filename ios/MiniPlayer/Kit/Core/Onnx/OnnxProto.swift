// Minimal, dependency-free ONNX model reader: protobuf wire-format parsing of
// ModelProto / GraphProto / NodeProto / TensorProto / AttributeProto plus the
// tensor value type (`OnnxTensor`) used by the pure-Swift executor.
//
// Initializer weights stored as `raw_data` are referenced zero-copy from the
// (memory-mapped) model bytes, so a 110 MB model costs ~0 dirty memory.

import Foundation

// MARK: - Errors

public enum OnnxError: Error, LocalizedError {
  /// Malformed protobuf / ONNX structure.
  case parse(String)
  /// Operator (or operator configuration) not implemented by this engine.
  case unsupportedOperator(op: String, node: String, detail: String)
  /// Shape / broadcasting / rank error at run time.
  case shape(String)
  /// A required graph input (or output buffer) was not provided.
  case missingInput(String)
  /// Element type mismatch (e.g. int64 tensor where float is required).
  case type(String)

  public var errorDescription: String? {
    switch self {
    case .parse(let m): return "ONNX parse error: \(m)"
    case .unsupportedOperator(let op, let node, let d):
      return "ONNX unsupported operator \(op) (node \(node))\(d.isEmpty ? "" : ": \(d)")"
    case .shape(let m): return "ONNX shape error: \(m)"
    case .missingInput(let m): return "ONNX missing input: \(m)"
    case .type(let m): return "ONNX type error: \(m)"
    }
  }
}

// MARK: - Tensor

/// Element types supported by the engine (ONNX TensorProto.DataType values).
/// Other integer types are widened to int64 and double is narrowed to float at load.
public enum OnnxDataType: Int, Sendable {
  case float = 1
  case int64 = 7
  case bool = 9

  var byteSize: Int {
    switch self {
    case .float: return 4
    case .int64: return 8
    case .bool: return 1
    }
  }
}

/// Reference-counted byte buffer. Either owned (allocated, freed on deinit) or
/// borrowed (points into the mapped model / a caller buffer, kept alive by
/// `keepAlive`).
final class OnnxStorage {
  let raw: UnsafeMutableRawPointer
  let byteCount: Int
  let owned: Bool
  private let keepAlive: AnyObject?

  init(byteCount: Int) {
    self.byteCount = byteCount
    self.raw = UnsafeMutableRawPointer.allocate(byteCount: max(byteCount, 16), alignment: 64)
    self.owned = true
    self.keepAlive = nil
  }

  init(borrowing raw: UnsafeMutableRawPointer, byteCount: Int, keepAlive: AnyObject?) {
    self.raw = raw
    self.byteCount = byteCount
    self.owned = false
    self.keepAlive = keepAlive
  }

  deinit {
    if owned { raw.deallocate() }
  }
}

/// An n-dimensional tensor (row-major, contiguous) of float32, int64 or bool.
public struct OnnxTensor {
  public let shape: [Int]
  public let dataType: OnnxDataType
  var storage: OnnxStorage
  /// Byte offset of element 0 inside `storage` (zero-copy views).
  let byteOffset: Int

  /// Number of elements.
  public var count: Int { OnnxTensor.elementCount(shape) }
  public var rank: Int { shape.count }

  static func elementCount(_ shape: [Int]) -> Int {
    var n = 1
    for d in shape { n *= d }
    return n
  }

  init(shape: [Int], dataType: OnnxDataType, storage: OnnxStorage, byteOffset: Int = 0) {
    self.shape = shape
    self.dataType = dataType
    self.storage = storage
    self.byteOffset = byteOffset
  }

  /// Allocates an uninitialized tensor.
  init(uninitialized shape: [Int], dataType: OnnxDataType) {
    let n = OnnxTensor.elementCount(shape)
    self.init(
      shape: shape, dataType: dataType,
      storage: OnnxStorage(byteCount: n * dataType.byteSize))
  }

  /// Zero-filled tensor.
  static func zeros(_ shape: [Int], _ dataType: OnnxDataType) -> OnnxTensor {
    let t = OnnxTensor(uninitialized: shape, dataType: dataType)
    memset(t.rawPointer, 0, t.count * dataType.byteSize)
    return t
  }

  public init(shape: [Int], floats: [Float]) {
    precondition(OnnxTensor.elementCount(shape) == floats.count, "shape/element count mismatch")
    self.init(uninitialized: shape, dataType: .float)
    floats.withUnsafeBufferPointer { src in
      if let b = src.baseAddress { self.floatPointer.update(from: b, count: floats.count) }
    }
  }

  public init(shape: [Int], int64s: [Int64]) {
    precondition(OnnxTensor.elementCount(shape) == int64s.count, "shape/element count mismatch")
    self.init(uninitialized: shape, dataType: .int64)
    int64s.withUnsafeBufferPointer { src in
      if let b = src.baseAddress { self.int64Pointer.update(from: b, count: int64s.count) }
    }
  }

  public init(shape: [Int], bools: [Bool]) {
    precondition(OnnxTensor.elementCount(shape) == bools.count, "shape/element count mismatch")
    self.init(uninitialized: shape, dataType: .bool)
    let p = rawPointer.assumingMemoryBound(to: UInt8.self)
    for (i, b) in bools.enumerated() { p[i] = b ? 1 : 0 }
  }

  /// Copies `data` (float32) into a new tensor.
  public init(shape: [Int], floats data: UnsafeBufferPointer<Float>) {
    precondition(OnnxTensor.elementCount(shape) == data.count, "shape/element count mismatch")
    self.init(uninitialized: shape, dataType: .float)
    if let b = data.baseAddress { floatPointer.update(from: b, count: data.count) }
  }

  public static func scalar(_ v: Float) -> OnnxTensor { OnnxTensor(shape: [], floats: [v]) }
  public static func scalar(_ v: Int64) -> OnnxTensor { OnnxTensor(shape: [], int64s: [v]) }

  var rawPointer: UnsafeMutableRawPointer { storage.raw + byteOffset }
  var floatPointer: UnsafeMutablePointer<Float> { rawPointer.assumingMemoryBound(to: Float.self) }
  var int64Pointer: UnsafeMutablePointer<Int64> { rawPointer.assumingMemoryBound(to: Int64.self) }
  var boolPointer: UnsafeMutablePointer<UInt8> { rawPointer.assumingMemoryBound(to: UInt8.self) }

  public var floats: [Float] {
    switch dataType {
    case .float: return Array(UnsafeBufferPointer(start: floatPointer, count: count))
    case .int64: return int64s.map { Float($0) }
    case .bool: return bools.map { $0 ? 1 : 0 }
    }
  }

  public var int64s: [Int64] {
    switch dataType {
    case .int64: return Array(UnsafeBufferPointer(start: int64Pointer, count: count))
    case .float: return floats.map { Int64($0) }
    case .bool: return bools.map { $0 ? 1 : 0 }
    }
  }

  public var bools: [Bool] {
    switch dataType {
    case .bool: return UnsafeBufferPointer(start: boolPointer, count: count).map { $0 != 0 }
    case .float: return floats.map { $0 != 0 }
    case .int64: return int64s.map { $0 != 0 }
    }
  }

  /// Read-only access to float32 contents without copying.
  public func withFloatBuffer<R>(_ body: (UnsafeBufferPointer<Float>) throws -> R) throws -> R {
    guard dataType == .float else { throw OnnxError.type("tensor is \(dataType), not float") }
    return try body(UnsafeBufferPointer(start: floatPointer, count: count))
  }

  /// Same storage, different shape (element count must match).
  func reshaped(_ newShape: [Int]) -> OnnxTensor {
    OnnxTensor(shape: newShape, dataType: dataType, storage: storage, byteOffset: byteOffset)
  }

  /// Integer contents as `[Int]` (for shape-like inputs).
  func intValues() -> [Int] {
    switch dataType {
    case .int64:
      let p = int64Pointer
      return (0..<count).map { Int(p[$0]) }
    case .float:
      let p = floatPointer
      return (0..<count).map { Int(p[$0]) }
    case .bool:
      let p = boolPointer
      return (0..<count).map { Int(p[$0]) }
    }
  }

  /// First element as Double (any type).
  func scalarDouble() -> Double {
    guard count > 0 else { return 0 }
    switch dataType {
    case .float: return Double(floatPointer[0])
    case .int64: return Double(int64Pointer[0])
    case .bool: return boolPointer[0] != 0 ? 1 : 0
    }
  }
}

// MARK: - Graph structures

enum OnnxAttribute {
  case float(Float)
  case int(Int)
  case string(String)
  case tensor(OnnxTensor)
  case floats([Float])
  case ints([Int])
  case strings([String])
  case unsupported(Int)
}

struct OnnxNodeProto {
  var name = ""
  var opType = ""
  var domain = ""
  var inputs: [String] = []
  var outputs: [String] = []
  var attributes: [String: OnnxAttribute] = [:]

  func int(_ k: String, _ def: Int) -> Int {
    if case .int(let v)? = attributes[k] { return v }
    return def
  }
  func float(_ k: String, _ def: Float) -> Float {
    if case .float(let v)? = attributes[k] { return v }
    if case .int(let v)? = attributes[k] { return Float(v) }
    return def
  }
  func ints(_ k: String) -> [Int]? {
    if case .ints(let v)? = attributes[k] { return v }
    if case .int(let v)? = attributes[k] { return [v] }
    return nil
  }
  func string(_ k: String, _ def: String) -> String {
    if case .string(let v)? = attributes[k] { return v }
    return def
  }
}

struct OnnxValueInfo {
  var name = ""
  var elemType = 0
  /// -1 for symbolic / unknown dims.
  var dims: [Int] = []
}

struct OnnxGraphProto {
  var name = ""
  var nodes: [OnnxNodeProto] = []
  var initializers: [(String, OnnxTensor)] = []
  var inputs: [OnnxValueInfo] = []
  var outputs: [OnnxValueInfo] = []
}

struct OnnxModelProto {
  var irVersion = 0
  var opsetVersion = 0
  var producerName = ""
  var graph = OnnxGraphProto()
}

// MARK: - Protobuf wire reader

struct ProtoReader {
  let base: UnsafePointer<UInt8>
  var pos: Int
  let end: Int

  init(base: UnsafePointer<UInt8>, start: Int, end: Int) {
    self.base = base
    self.pos = start
    self.end = end
  }

  var atEnd: Bool { pos >= end }

  mutating func varint() throws -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    while true {
      guard pos < end else { throw OnnxError.parse("truncated varint") }
      let b = base[pos]
      pos += 1
      result |= UInt64(b & 0x7F) << shift
      if b & 0x80 == 0 { return result }
      shift += 7
      if shift >= 64 { throw OnnxError.parse("varint too long") }
    }
  }

  mutating func key() throws -> (field: Int, wire: Int) {
    let k = try varint()
    return (Int(k >> 3), Int(k & 7))
  }

  mutating func fixed32() throws -> UInt32 {
    guard pos + 4 <= end else { throw OnnxError.parse("truncated fixed32") }
    let v = UnsafeRawPointer(base + pos).loadUnaligned(as: UInt32.self)
    pos += 4
    return UInt32(littleEndian: v)
  }

  mutating func fixed64() throws -> UInt64 {
    guard pos + 8 <= end else { throw OnnxError.parse("truncated fixed64") }
    let v = UnsafeRawPointer(base + pos).loadUnaligned(as: UInt64.self)
    pos += 8
    return UInt64(littleEndian: v)
  }

  /// Returns (start, end) of a length-delimited field and advances past it.
  mutating func lengthDelimited() throws -> (Int, Int) {
    let len64 = try varint()
    guard len64 <= UInt64(end - pos) else {
      throw OnnxError.parse("truncated length-delimited field")
    }
    let s = pos
    pos += Int(len64)
    return (s, pos)
  }

  mutating func string() throws -> String {
    let (s, e) = try lengthDelimited()
    return String(decoding: UnsafeBufferPointer(start: base + s, count: e - s), as: UTF8.self)
  }

  mutating func sub() throws -> ProtoReader {
    let (s, e) = try lengthDelimited()
    return ProtoReader(base: base, start: s, end: e)
  }

  mutating func skip(_ wire: Int) throws {
    switch wire {
    case 0: _ = try varint()
    case 1:
      guard pos + 8 <= end else { throw OnnxError.parse("truncated fixed64") }
      pos += 8
    case 2: _ = try lengthDelimited()
    case 5:
      guard pos + 4 <= end else { throw OnnxError.parse("truncated fixed32") }
      pos += 4
    default: throw OnnxError.parse("unsupported wire type \(wire)")
    }
  }

  /// Repeated int64 (packed or unpacked).
  mutating func appendInt64s(wire: Int, into out: inout [Int64]) throws {
    if wire == 2 {
      var r = try sub()
      while !r.atEnd { out.append(Int64(bitPattern: try r.varint())) }
    } else if wire == 0 {
      out.append(Int64(bitPattern: try varint()))
    } else {
      throw OnnxError.parse("bad wire type \(wire) for int64")
    }
  }

  /// Repeated float (packed or unpacked).
  mutating func appendFloats(wire: Int, into out: inout [Float]) throws {
    if wire == 2 {
      var r = try sub()
      while !r.atEnd { out.append(Float(bitPattern: try r.fixed32())) }
    } else if wire == 5 {
      out.append(Float(bitPattern: try fixed32()))
    } else {
      throw OnnxError.parse("bad wire type \(wire) for float")
    }
  }

  mutating func appendDoubles(wire: Int, into out: inout [Double]) throws {
    if wire == 2 {
      var r = try sub()
      while !r.atEnd { out.append(Double(bitPattern: try r.fixed64())) }
    } else if wire == 1 {
      out.append(Double(bitPattern: try fixed64()))
    } else {
      throw OnnxError.parse("bad wire type \(wire) for double")
    }
  }
}

// MARK: - ONNX message parsing

enum OnnxProtoParser {
  /// Parses a serialized ModelProto. `keepAlive` owns the bytes at `base` and
  /// is retained by every zero-copy initializer.
  static func parseModel(base: UnsafePointer<UInt8>, count: Int, keepAlive: AnyObject) throws
    -> OnnxModelProto
  {
    var r = ProtoReader(base: base, start: 0, end: count)
    var model = OnnxModelProto()
    var sawGraph = false
    while !r.atEnd {
      let (f, w) = try r.key()
      switch (f, w) {
      case (1, 0): model.irVersion = Int(truncatingIfNeeded: try r.varint())
      case (2, 2): model.producerName = try r.string()
      case (7, 2):
        var g = try r.sub()
        model.graph = try parseGraph(&g, keepAlive: keepAlive)
        sawGraph = true
      case (8, 2):
        var o = try r.sub()
        var domain = ""
        var version = 0
        while !o.atEnd {
          let (ff, ww) = try o.key()
          if ff == 1 && ww == 2 {
            domain = try o.string()
          } else if ff == 2 && ww == 0 {
            version = Int(truncatingIfNeeded: try o.varint())
          } else {
            try o.skip(ww)
          }
        }
        if domain.isEmpty || domain == "ai.onnx" { model.opsetVersion = version }
      default: try r.skip(w)
      }
    }
    guard sawGraph else { throw OnnxError.parse("ModelProto has no graph") }
    return model
  }

  static func parseGraph(_ r: inout ProtoReader, keepAlive: AnyObject) throws -> OnnxGraphProto {
    var g = OnnxGraphProto()
    while !r.atEnd {
      let (f, w) = try r.key()
      switch (f, w) {
      case (1, 2):
        var n = try r.sub()
        g.nodes.append(try parseNode(&n, keepAlive: keepAlive))
      case (2, 2): g.name = try r.string()
      case (5, 2):
        var t = try r.sub()
        g.initializers.append(try parseTensor(&t, keepAlive: keepAlive))
      case (11, 2):
        var v = try r.sub()
        g.inputs.append(try parseValueInfo(&v))
      case (12, 2):
        var v = try r.sub()
        g.outputs.append(try parseValueInfo(&v))
      case (15, 2):
        throw OnnxError.parse("sparse initializers are not supported")
      default: try r.skip(w)
      }
    }
    return g
  }

  static func parseValueInfo(_ r: inout ProtoReader) throws -> OnnxValueInfo {
    var v = OnnxValueInfo()
    while !r.atEnd {
      let (f, w) = try r.key()
      if f == 1 && w == 2 {
        v.name = try r.string()
      } else if f == 2 && w == 2 {
        var tp = try r.sub()  // TypeProto
        while !tp.atEnd {
          let (tf, tw) = try tp.key()
          guard tf == 1 && tw == 2 else { try tp.skip(tw); continue }
          var tt = try tp.sub()  // TypeProto.Tensor
          while !tt.atEnd {
            let (ef, ew) = try tt.key()
            if ef == 1 && ew == 0 {
              v.elemType = Int(truncatingIfNeeded: try tt.varint())
            } else if ef == 2 && ew == 2 {
              var sp = try tt.sub()  // TensorShapeProto
              while !sp.atEnd {
                let (sf, sw) = try sp.key()
                guard sf == 1 && sw == 2 else { try sp.skip(sw); continue }
                var d = try sp.sub()
                var dim = -1
                while !d.atEnd {
                  let (df, dw) = try d.key()
                  if df == 1 && dw == 0 {
                    dim = Int(Int64(bitPattern: try d.varint()))
                  } else {
                    try d.skip(dw)
                  }
                }
                v.dims.append(dim)
              }
            } else {
              try tt.skip(ew)
            }
          }
        }
      } else {
        try r.skip(w)
      }
    }
    return v
  }

  static func parseNode(_ r: inout ProtoReader, keepAlive: AnyObject) throws -> OnnxNodeProto {
    var n = OnnxNodeProto()
    while !r.atEnd {
      let (f, w) = try r.key()
      switch (f, w) {
      case (1, 2): n.inputs.append(try r.string())
      case (2, 2): n.outputs.append(try r.string())
      case (3, 2): n.name = try r.string()
      case (4, 2): n.opType = try r.string()
      case (7, 2): n.domain = try r.string()
      case (5, 2):
        var a = try r.sub()
        let (name, attr) = try parseAttribute(&a, keepAlive: keepAlive)
        n.attributes[name] = attr
      default: try r.skip(w)
      }
    }
    return n
  }

  static func parseAttribute(_ r: inout ProtoReader, keepAlive: AnyObject) throws -> (
    String, OnnxAttribute
  ) {
    var name = ""
    var type = 0
    var f: Float = 0
    var i: Int64 = 0
    var s = ""
    var t: OnnxTensor?
    var floats: [Float] = []
    var ints: [Int64] = []
    var strings: [String] = []
    while !r.atEnd {
      let (fn, w) = try r.key()
      switch (fn, w) {
      case (1, 2): name = try r.string()
      case (20, 0): type = Int(truncatingIfNeeded: try r.varint())
      case (2, 5): f = Float(bitPattern: try r.fixed32())
      case (3, 0): i = Int64(bitPattern: try r.varint())
      case (4, 2): s = try r.string()
      case (5, 2):
        var tr = try r.sub()
        t = try parseTensor(&tr, keepAlive: keepAlive).1
      case (7, _): try r.appendFloats(wire: w, into: &floats)
      case (8, _): try r.appendInt64s(wire: w, into: &ints)
      case (9, 2): strings.append(try r.string())
      default: try r.skip(w)
      }
    }
    // AttributeProto.AttributeType: FLOAT=1 INT=2 STRING=3 TENSOR=4 GRAPH=5
    // FLOATS=6 INTS=7 STRINGS=8 TENSORS=9 GRAPHS=10.
    var inferred = type
    if inferred == 0 {  // very old IR: infer from the populated field
      if t != nil {
        inferred = 4
      } else if !floats.isEmpty {
        inferred = 6
      } else if !ints.isEmpty {
        inferred = 7
      } else if !strings.isEmpty {
        inferred = 8
      } else if !s.isEmpty {
        inferred = 3
      } else if f != 0 {
        inferred = 1
      } else {
        inferred = 2
      }
    }
    switch inferred {
    case 1: return (name, .float(f))
    case 2: return (name, .int(Int(i)))
    case 3: return (name, .string(s))
    case 4:
      guard let t = t else { throw OnnxError.parse("tensor attribute \(name) without tensor") }
      return (name, .tensor(t))
    case 6: return (name, .floats(floats))
    case 7: return (name, .ints(ints.map { Int($0) }))
    case 8: return (name, .strings(strings))
    default: return (name, .unsupported(inferred))
    }
  }

  static func parseTensor(_ r: inout ProtoReader, keepAlive: AnyObject) throws -> (
    String, OnnxTensor
  ) {
    var dims: [Int64] = []
    var dataType = 0
    var name = ""
    var floatData: [Float] = []
    var intData: [Int64] = []  // int32_data / int64_data / uint64_data payloads
    var doubleData: [Double] = []
    var raw: (Int, Int)?
    var external = false
    while !r.atEnd {
      let (f, w) = try r.key()
      switch (f, w) {
      case (1, _): try r.appendInt64s(wire: w, into: &dims)
      case (2, 0): dataType = Int(truncatingIfNeeded: try r.varint())
      case (4, _): try r.appendFloats(wire: w, into: &floatData)
      case (5, _), (7, _), (11, _): try r.appendInt64s(wire: w, into: &intData)
      case (8, 2): name = try r.string()
      case (9, 2): raw = try r.lengthDelimited()
      case (10, _): try r.appendDoubles(wire: w, into: &doubleData)
      case (14, 0): external = (try r.varint()) == 1
      default: try r.skip(w)
      }
    }
    if external { throw OnnxError.parse("tensor \(name): external data is not supported") }
    let shape = dims.map { Int($0) }
    if shape.contains(where: { $0 < 0 }) { throw OnnxError.parse("tensor \(name): negative dim") }
    let n = OnnxTensor.elementCount(shape)
    let base = r.base

    func rawSlice(_ elemSize: Int) throws -> UnsafeRawPointer? {
      guard let (s, e) = raw else { return nil }
      guard e - s == n * elemSize else {
        throw OnnxError.parse(
          "tensor \(name): raw_data has \(e - s) bytes, expected \(n * elemSize)")
      }
      return UnsafeRawPointer(base + s)
    }

    switch dataType {
    case 1:  // FLOAT
      if let p = try rawSlice(4) {
        // Zero-copy reference into the mapped model bytes (arm64 tolerates
        // the possibly unaligned address for both scalar and NEON/AMX loads).
        let st = OnnxStorage(
          borrowing: UnsafeMutableRawPointer(mutating: p), byteCount: n * 4,
          keepAlive: keepAlive)
        return (name, OnnxTensor(shape: shape, dataType: .float, storage: st))
      }
      guard floatData.count == n else {
        throw OnnxError.parse("tensor \(name): float_data count mismatch")
      }
      return (name, OnnxTensor(shape: shape, floats: floatData))
    case 7:  // INT64
      if let p = try rawSlice(8) {
        let t = OnnxTensor(uninitialized: shape, dataType: .int64)
        memcpy(t.rawPointer, p, n * 8)
        return (name, t)
      }
      guard intData.count == n else {
        throw OnnxError.parse("tensor \(name): int64_data count mismatch")
      }
      return (name, OnnxTensor(shape: shape, int64s: intData))
    case 2, 3, 4, 5, 6, 12, 13:  // UINT8 INT8 UINT16 INT16 INT32 UINT32 UINT64 → int64
      if raw != nil {
        let size: Int
        switch dataType {
        case 6, 12: size = 4
        case 4, 5: size = 2
        case 13: size = 8
        default: size = 1
        }
        guard let p = try rawSlice(size) else {
          throw OnnxError.parse("tensor \(name): bad raw data")
        }
        var vals = [Int64](repeating: 0, count: n)
        for k in 0..<n {
          let q = p + k * size
          switch dataType {
          case 6: vals[k] = Int64(q.loadUnaligned(as: Int32.self))
          case 12: vals[k] = Int64(q.loadUnaligned(as: UInt32.self))
          case 5: vals[k] = Int64(q.loadUnaligned(as: Int16.self))
          case 4: vals[k] = Int64(q.loadUnaligned(as: UInt16.self))
          case 3: vals[k] = Int64(q.loadUnaligned(as: Int8.self))
          case 13: vals[k] = Int64(bitPattern: q.loadUnaligned(as: UInt64.self))
          default: vals[k] = Int64(q.loadUnaligned(as: UInt8.self))
          }
        }
        return (name, OnnxTensor(shape: shape, int64s: vals))
      }
      guard intData.count == n else {
        throw OnnxError.parse("tensor \(name): int data count mismatch")
      }
      return (name, OnnxTensor(shape: shape, int64s: intData))
    case 9:  // BOOL
      if let p = try rawSlice(1) {
        let t = OnnxTensor(uninitialized: shape, dataType: .bool)
        memcpy(t.rawPointer, p, n)
        return (name, t)
      }
      guard intData.count == n else {
        throw OnnxError.parse("tensor \(name): bool data count mismatch")
      }
      return (name, OnnxTensor(shape: shape, bools: intData.map { $0 != 0 }))
    case 11:  // DOUBLE → float32
      if let p = try rawSlice(8) {
        var vals = [Float](repeating: 0, count: n)
        for k in 0..<n { vals[k] = Float((p + k * 8).loadUnaligned(as: Double.self)) }
        return (name, OnnxTensor(shape: shape, floats: vals))
      }
      guard doubleData.count == n else {
        throw OnnxError.parse("tensor \(name): double_data count mismatch")
      }
      return (name, OnnxTensor(shape: shape, floats: doubleData.map { Float($0) }))
    default:
      throw OnnxError.parse("tensor \(name): unsupported data type \(dataType)")
    }
  }
}
