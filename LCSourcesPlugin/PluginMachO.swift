import Foundation

enum MachOUUIDs {
    static func read(at url: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: url,
                                   options: [.mappedIfSafe]) else {
            return []
        }
        var uuids: Set<String> = []
        func u32(_ offset: Int, bigEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let bytes = [UInt8](data[offset..<offset + 4])
            let value = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return bigEndian ? value : value.byteSwapped
        }
        func sliceUUIDs(at base: Int) {
            // MH_MAGIC_64 (little-endian on disk: cf fa ed fe).
            guard base + 32 <= data.count,
                  data[base] == 0xcf, data[base + 1] == 0xfa,
                  data[base + 2] == 0xed, data[base + 3] == 0xfe,
                  let ncmds = u32(base + 16, bigEndian: false) else {
                return
            }
            var offset = base + 32
            for _ in 0..<min(ncmds, 512) {
                guard let cmd = u32(offset, bigEndian: false),
                      let cmdSize = u32(offset + 4, bigEndian: false),
                      cmdSize >= 8 else { return }
                if cmd == 0x1b, cmdSize >= 24, offset + 24 <= data.count {
                    let hex = data[offset + 8..<offset + 24]
                        .map { String(format: "%02X", $0) }.joined()
                    uuids.insert(hex)
                }
                offset += Int(cmdSize)
            }
        }
        guard data.count >= 8 else { return [] }
        // FAT_MAGIC (ca fe ba be, big-endian header) or thin.
        if data[0] == 0xca, data[1] == 0xfe,
           data[2] == 0xba, data[3] == 0xbe {
            guard let count = u32(4, bigEndian: true) else { return [] }
            for index in 0..<min(Int(count), 16) {
                let entry = 8 + index * 20
                if let offset = u32(entry + 8, bigEndian: true) {
                    sliceUUIDs(at: Int(offset))
                }
            }
        } else {
            sliceUUIDs(at: 0)
        }
        return uuids
    }
}

extension MachOUUIDs {
    /// True when the file is a Mach-O dylib (thin or fat with a
    /// dylib slice): MH_DYLIB filetype at offset 12 of a slice.
    static func isDylib(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url,
                                   options: [.mappedIfSafe]),
              data.count >= 32 else { return false }
        func sliceIsDylib(_ base: Int) -> Bool {
            guard base + 32 <= data.count,
                  data[base] == 0xcf, data[base + 1] == 0xfa,
                  data[base + 2] == 0xed, data[base + 3] == 0xfe
            else { return false }
            let filetype = UInt32(data[base + 12])
                | UInt32(data[base + 13]) << 8
                | UInt32(data[base + 14]) << 16
                | UInt32(data[base + 15]) << 24
            return filetype == 6 // MH_DYLIB
        }
        if data[0] == 0xca, data[1] == 0xfe,
           data[2] == 0xba, data[3] == 0xbe {
            let count = Int(data[7])
            for index in 0..<min(count, 16) {
                let entry = 8 + index * 20
                guard entry + 12 <= data.count else { return false }
                let offset = Int(data[entry + 8]) << 24
                    | Int(data[entry + 9]) << 16
                    | Int(data[entry + 10]) << 8
                    | Int(data[entry + 11])
                if sliceIsDylib(offset) { return true }
            }
            return false
        }
        return sliceIsDylib(0)
    }
}

