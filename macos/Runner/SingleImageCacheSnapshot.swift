import Darwin
import FlutterMacOS

func cloneSingleImageCache(_ arguments: Any?, result: @escaping FlutterResult) {
  guard let paths = arguments as? [String: String],
        let cachePath = paths["cachePath"], cachePath.hasPrefix("/"), !cachePath.utf8.contains(0),
        let stagingPath = paths["stagingPath"], stagingPath.hasPrefix("/"), !stagingPath.utf8.contains(0) else {
    result(false)
    return
  }

  DispatchQueue.global(qos: .userInitiated).async {
    let cloned = cloneCacheFile(at: cachePath, to: stagingPath)
    DispatchQueue.main.async { result(cloned) }
  }
}

private func cloneCacheFile(at path: String, to stagingPath: String) -> Bool {
  // Check and clone the same file descriptor, even if the cache path is replaced.
  let file = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
  guard file >= 0 else { return false }
  defer { close(file) }

  var info = stat()
  // Cloneable cache entries must be regular, readable and safe to remove once staged.
  guard fstat(file, &info) == 0,
        (info.st_mode & S_IFMT) == S_IFREG,
        (info.st_mode & S_IRUSR) != 0,
        info.st_flags == 0 else { return false }

  // Cache expiry uses access time, which a clone alone does not update.
  var byte: UInt8 = 0
  guard pread(file, &byte, 1, 0) == 1 else { return false }

  return fclonefileat(file, AT_FDCWD, stagingPath, UInt32(CLONE_NOOWNERCOPY)) == 0
}
