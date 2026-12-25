import Darwin
import Foundation
import KryCommanderCore

/// `copyfile(3)` with `COPYFILE_ALL | COPYFILE_EXCL`: keeps tags, extended attributes, ACLs and comments, never overwrites,
/// and can be stopped from the progress callback (about every 1 MiB). ADR 0007.
struct CopyfileCopier: FileCopier {
    private final class Context { let step: (Int64) -> Bool; init(_ s: @escaping (Int64) -> Bool) { step = s } }

    func copy(_ from: URL, to: URL, clone: Bool, progress: @Sendable (Int64) -> Bool) throws(CoreError) -> Bool {
        guard progress(0) else { return false }
        guard let state = copyfile_state_alloc() else { throw .io(path: to.path, message: "copyfile_state_alloc") }
        defer { copyfile_state_free(state) }
        var stopped = false
        let rc: Int32 = withoutActuallyEscaping(progress) { p in
            let ctx = Context { p($0) }
            let cb: copyfile_callback_t = { what, stage, st, _, _, raw in
                guard what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, let st, let raw else { return COPYFILE_CONTINUE }
                var copied: off_t = 0
                copyfile_state_get(st, UInt32(COPYFILE_STATE_COPIED), &copied)
                return Unmanaged<Context>.fromOpaque(raw).takeUnretainedValue().step(Int64(copied)) ? COPYFILE_CONTINUE : COPYFILE_QUIT
            }
            let ptr = Unmanaged.passRetained(ctx)
            defer { ptr.release() }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(cb, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), ptr.toOpaque())
            let r = copyfile(from.path, to.path, state, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW))
            if r != 0, errno == ECANCELED { stopped = true }
            return r
        }
        if stopped { return false }
        if rc != 0 {
            let e = errno
            throw e == EEXIST ? .alreadyExists(to.path) : e == EACCES ? .permissionDenied(to.path)
                : .io(path: to.path, message: String(cString: strerror(e)))
        }
        return true
    }
}
