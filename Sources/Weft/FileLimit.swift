import Darwin

/// Descriptors wanted: 16 000 TCP flows with two each, and some for the rest.
let wantedFileLimit: rlim_t = 65_536

/// The soft limit to ask for: never above the hard limit or `kern.maxfilesperproc`, which macOS enforces
/// (it refuses `RLIM_INFINITY` and anything higher), and never below what the process already has.
func fileLimit(soft: rlim_t, hard: rlim_t, maxPerProcess: rlim_t?) -> rlim_t {
  var target = min(hard, wantedFileLimit)
  if let maxPerProcess { target = min(target, maxPerProcess) }
  return max(soft, target)
}

/// At start, before the first socket: Finder launches an app with 256 descriptors.
func raiseFileLimit() {
  var limits = rlimit()
  guard getrlimit(RLIMIT_NOFILE, &limits) == 0 else { return }
  var perProcess: Int32 = 0
  var size = MemoryLayout<Int32>.size
  let known = sysctlbyname("kern.maxfilesperproc", &perProcess, &size, nil, 0) == 0
  let target = fileLimit(
    soft: limits.rlim_cur, hard: limits.rlim_max, maxPerProcess: known ? rlim_t(perProcess) : nil)
  guard target > limits.rlim_cur else { return }
  limits.rlim_cur = target
  _ = setrlimit(RLIMIT_NOFILE, &limits)
}
