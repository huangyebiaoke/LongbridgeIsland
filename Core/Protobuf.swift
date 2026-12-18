import Foundation

// MARK: - 极简 Protobuf 写入器
// 长桥 OpenAPI 只需编码很短的请求体（字段类型仅 string / int / bool），
// 手写编码比引入 swift-protobuf 依赖更轻便。
struct ProtoWriter {
    private(set) var data = Data()

    mutating func varint(_ value: UInt64) {
        var v = value
        while true {
            var byte = UInt8(v & 0x7f)
            v >>= 7
            if v != 0 {
                byte |= 0x80
                data.append(byte)
            } else {
                data.append(byte)
                return
            }
        }
    }

    private mutating func tag(_ field: Int, _ wireType: Int) {
        varint(UInt64((field << 3) | wireType))
    }

    mutating func string(_ field: Int, _ value: String) {
        let bytes = Array(value.utf8)
        tag(field, 2)
        varint(UInt64(bytes.count))
        data.append(contentsOf: bytes)
    }

    mutating func int(_ field: Int, _ value: UInt64) {
        tag(field, 0)
        varint(value)
    }

    mutating func bool(_ field: Int, _ value: Bool) {
        tag(field, 0)
        varint(value ? 1 : 0)
    }
}

// MARK: - 极简 Protobuf 读取器
// 行情推送里的字段会做增量下发（只带变化的字段），所以必须能处理任意字段顺序、
// 缺失字段（返回 nil 表示"本次推送未变化"）。
struct ProtoValue {
    enum Kind {
        case int(UInt64)
        case bytes(Data)
    }
    var fields: [Int: [Kind]] = [:]

    init(_ data: Data) {
        var index = data.startIndex
        let end = data.endIndex
        while index < end {
            guard let (key, next) = Self.readVarint(data, index) else { return }
            index = next
            let field = Int(key >> 3)
            let wire = Int(key & 0x07)
            switch wire {
            case 0:
                guard let (v, n) = Self.readVarint(data, index) else { return }
                index = n
                fields[field, default: []].append(.int(v))
            case 1:
                guard data.distance(from: index, to: end) >= 8 else { return }
                index = data.index(index, offsetBy: 8)
            case 2:
                guard let (len, n) = Self.readVarint(data, index) else { return }
                let count = Int(len)
                guard data.distance(from: n, to: end) >= count else { return }
                let stop = data.index(n, offsetBy: count)
                fields[field, default: []].append(.bytes(data[n..<stop]))
                index = stop
            case 5:
                guard data.distance(from: index, to: end) >= 4 else { return }
                index = data.index(index, offsetBy: 4)
            default:
                return
            }
        }
    }

    func string(_ field: Int) -> String? {
        guard let list = fields[field] else { return nil }
        for item in list {
            if case .bytes(let d) = item { return String(data: d, encoding: .utf8) }
        }
        return nil
    }

    func double(_ field: Int) -> Double? {
        guard let s = string(field) else { return nil }
        return Double(s)
    }

    func int(_ field: Int) -> Int? {
        guard let list = fields[field] else { return nil }
        for item in list {
            if case .int(let v) = item { return Int(v) }
        }
        return nil
    }

    func long(_ field: Int) -> Int64? {
        guard let list = fields[field] else { return nil }
        for item in list {
            if case .int(let v) = item { return Int64(bitPattern: v) }
        }
        return nil
    }

    private static func readVarint(_ data: Data, _ start: Data.Index) -> (UInt64, Data.Index)? {
        var shift: UInt64 = 0
        var result: UInt64 = 0
        var index = start
        while index < data.endIndex {
            let byte = data[index]
            result |= UInt64(byte & 0x7f) << shift
            index = data.index(index, offsetBy: 1)
            if byte & 0x80 == 0 { return (result, index) }
            shift += 7
            if shift > 63 { return nil }
        }
        return nil
    }
}
