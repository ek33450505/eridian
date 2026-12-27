import Foundation

/// The folder with the ring of frame files. It works through an open directory, so a folder that is swapped
/// for a link later on cannot redirect the writes. One helper owns a folder at a time.
///
/// A frame is written under a spare name and then takes its slot's name in one step, so nobody reads half of
/// one. The file it replaces becomes the next spare. Reusing mapped files matters: writing new ones sends every
/// frame to the disk, 16 MB a second, while the system writes a mapped file back only now and then.
/// So a reader has until the slot comes round again to finish, even if it already opened the file.
final class FrameFolder {
  static let slotCount = 6
  private static let spareName = "next.rgba"
  private static let slotNames = (0..<slotCount).map { "\($0).rgba" }
  /// How long to wait for a helper that is just leaving.
  private static let lockPatience = 1.0

  private let directory: Int32
  private var slots = [MappedFile?](repeating: nil, count: slotCount)
  private var spare: MappedFile?

  init(_ path: String) throws {
    // A trailing slash would make the system follow a link.
    var path = path
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    if mkdir(path, 0o700) != 0 && errno != EEXIST {
      throw RendererError("cannot create \(path): \(String(cString: strerror(errno)))")
    }
    // From here on every error ends the program or drops this object, and `deinit` closes the directory.
    directory = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard directory >= 0 else { throw RendererError("\(path) is a link or not a folder") }
    var info = stat()
    guard fstat(directory, &info) == 0, info.st_uid == getuid() else {
      throw RendererError("\(path) belongs to someone else")
    }
    guard info.st_mode & (S_IWGRP | S_IWOTH) == 0 else {
      throw RendererError("\(path) can be written by others")
    }
    try lock(path)
    try reclaim(path)
  }

  /// Closing the directory also gives up the lock.
  deinit { if directory >= 0 { close(directory) } }

  func write(_ picture: UnsafeRawBufferPointer, slot: Int) throws {
    if let spare, spare.size == picture.count {
      spare.fill(with: picture)
    } else {
      remove(spare, named: Self.spareName)
      spare = nil
      spare = try MappedFile(in: directory, name: Self.spareName, contents: picture)
    }
    let name = Self.slotNames[slot]
    if slots[slot] != nil,
      renameatx_np(directory, Self.spareName, directory, name, UInt32(RENAME_SWAP)) == 0
    {
      swap(&slots[slot], &spare)
      return
    }
    // The slot has no file yet, or this disk cannot swap two files.
    guard renameat(directory, Self.spareName, directory, name) == 0 else {
      throw RendererError.cannotWriteFrame
    }
    slots[slot] = spare
    spare = nil
  }

  /// Removes the files this helper made, and nothing else.
  func removeFrames() {
    for slot in slots.indices {
      remove(slots[slot], named: Self.slotNames[slot])
      slots[slot] = nil
    }
    remove(spare, named: Self.spareName)
    spare = nil
  }

  private func remove(_ file: MappedFile?, named name: String) {
    var info = stat()
    guard let file, fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
      info.st_ino == file.inode
    else { return }
    unlinkat(directory, name, 0)
  }

  private func lock(_ path: String) throws {
    let deadline = Date(timeIntervalSinceNow: Self.lockPatience)
    while flock(directory, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else {
        throw RendererError("\(path) is in use by another renderer")
      }
      usleep(50_000)
    }
  }

  /// Clears what a helper left behind when it crashed. Call it only with the lock held.
  private func reclaim(_ path: String) throws {
    let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard copy >= 0, let listing = fdopendir(copy) else {
      if copy >= 0 { close(copy) }
      throw RendererError("cannot look into \(path)")
    }
    defer { closedir(listing) }
    var leftovers: [String] = []
    while let entry = readdir(listing) {
      let name = withUnsafePointer(to: &entry.pointee.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
          String(cString: $0)
        }
      }
      if name == "." || name == ".." { continue }
      var info = stat()
      guard Self.slotNames.contains(name) || name == Self.spareName,
        fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
        info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid()
      else { throw RendererError("\(path) holds other files") }
      leftovers.append(name)
    }
    for name in leftovers { unlinkat(directory, name, 0) }
  }
}

/// A file that stays mapped into memory.
private final class MappedFile {
  let size: Int
  let inode: ino_t
  private let memory: UnsafeMutableRawPointer

  /// Creates the file. The first contents are written the usual way, so a full disk is an error here and not a
  /// crash when the memory is touched.
  init(in directory: Int32, name: String, contents: UnsafeRawBufferPointer) throws {
    let file = openat(directory, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw RendererError.cannotWriteFrame }
    defer { close(file) }
    do {
      var sent = 0
      while sent < contents.count {
        let count = Darwin.write(file, contents.baseAddress! + sent, contents.count - sent)
        if count > 0 {
          sent += count
        } else if errno != EINTR {
          throw RendererError.cannotWriteFrame
        }
      }
      var info = stat()
      guard fstat(file, &info) == 0,
        let memory = mmap(nil, contents.count, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0),
        memory != MAP_FAILED
      else { throw RendererError.cannotWriteFrame }
      self.memory = memory
      inode = info.st_ino
      size = contents.count
    } catch {
      unlinkat(directory, name, 0)  // half a file that nobody would remember
      throw error
    }
  }

  deinit { munmap(memory, size) }

  func fill(with contents: UnsafeRawBufferPointer) {
    memory.copyMemory(from: contents.baseAddress!, byteCount: size)
  }
}

extension RendererError {
  fileprivate static var cannotWriteFrame: RendererError {
    RendererError("cannot write a frame: \(String(cString: strerror(errno)))")
  }
}
