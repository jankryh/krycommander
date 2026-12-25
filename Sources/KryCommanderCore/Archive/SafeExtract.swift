import Foundation

/// Post-extraction check on the staging folder, before anything is published (ADR 0008). Walks with `lstat` semantics
/// (never follows a link), iteratively, and never deletes: on refusal the staging folder stays in the temp directory.
public enum SafeExtract {
    public static func validate(staging: URL, outputs: [String]) throws(CoreError) {
        let fm = FileManager()
        let root = staging.resolvingSymlinksInPath().path
        guard (try? fm.attributesOfItem(atPath: staging.path))?[.type] as? FileAttributeType == .typeDirectory else {
            throw .unsafeArchive(staging.path)
        }
        var stack = [staging.path]
        while let dir = stack.popLast() {
            let names = try fs(dir) { try fm.contentsOfDirectory(atPath: dir) }
            for name in names {
                let path = dir + "/" + name
                guard let a = try? fm.attributesOfItem(atPath: path) else { throw .unsafeArchive(path) }
                switch a[.type] as? FileAttributeType {
                case .typeDirectory: stack.append(path)
                case .typeRegular: if ((a[.referenceCount] as? NSNumber)?.intValue ?? 1) > 1 { throw .unsafeArchive(path) }   // hard link
                default: throw .unsafeArchive(path)                                                                         // symlink, FIFO, device, socket
                }
                if !URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(root + "/") { throw .unsafeArchive(path) }
            }
        }
        for o in outputs where (try? fm.attributesOfItem(atPath: staging.appendingPathComponent(o).path)) == nil {
            throw .unsafeArchive(staging.appendingPathComponent(o).path)
        }
    }
}
