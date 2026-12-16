import Foundation

/// Foundation's file operations are thread-safe. These services use only managers
/// with no mutable delegate and never change the working directory.
struct SharedFileManager: @unchecked Sendable {
    let manager: FileManager
}
