test_that("the shipped manifest parses and declares a version this package knows", {
  m <- displaceR:::read_manifest()
  expect_equal(as.integer(m$manifest_version), 1L)
  expect_true(is.list(m$versions))
})

test_that("displace_versions returns the documented columns even when empty", {
  v <- displace_versions()
  expect_s3_class(v, "data.frame")
  expect_true(all(c("version", "upstream_sha", "displace_version", "released",
                    "glibc", "is_default") %in% names(v)))
})

test_that("a manifest with entries is summarised correctly", {
  skip_if_not_installed("jsonlite")
  f <- withr_tempfile(".json")
  jsonlite::write_json(list(
    manifest_version = 1L,
    default = "1.6.6-aaaa",
    versions = list(
      "1.6.6-aaaa" = list(upstream_sha = "aaaa", displace_version = "1.6.6",
                          released = "2026-08-01",
                          builds = list("2.35" = list(url = "u1", sha256 = "s1"),
                                        "2.39" = list(url = "u2", sha256 = "s2"))),
      "1.6.6-bbbb" = list(upstream_sha = "bbbb", displace_version = "1.6.6",
                          released = "2026-07-01",
                          builds = list("2.35" = list(url = "u3", sha256 = "s3")))
    )
  ), f, auto_unbox = TRUE)

  m <- displaceR:::read_manifest(f)
  expect_equal(m$default, "1.6.6-aaaa")
  expect_length(m$versions, 2L)
})

test_that("the glibc build selection never picks something the host cannot run", {
  entry <- list(builds = list(
    "2.31" = list(url = "old"),
    "2.35" = list(url = "mid"),
    "2.39" = list(url = "new")
  ))

  ## These exercise the Linux selection path, so the host must look like Linux
  ## regardless of where the suite runs -- on macOS the os-arch branch would
  ## take over and never reach the glibc comparison.
  local_mocked_bindings(host_build_keys = function() character(0))

  ## A host with glibc 2.35 can run the 2.31 and 2.35 builds; the newest usable
  ## one wins.
  local_mocked_bindings(host_glibc = function() "2.35")
  expect_equal(displaceR:::select_build(entry, "v")$target, "2.35")

  local_mocked_bindings(host_glibc = function() "2.40")
  expect_equal(displaceR:::select_build(entry, "v")$target, "2.39")

  ## Nothing usable is an error naming the host's version, not a silent
  ## download that fails to start.
  local_mocked_bindings(host_glibc = function() "2.28")
  expect_error(displaceR:::select_build(entry, "v"), "glibc 2\\.28")
})

test_that("an unknown host glibc falls back to the oldest build, with a warning", {
  entry <- list(builds = list("2.31" = list(url = "old"),
                              "2.39" = list(url = "new")))
  local_mocked_bindings(host_build_keys = function() character(0))
  local_mocked_bindings(host_glibc = function() NA_character_)
  expect_warning(sel <- displaceR:::select_build(entry, "v"), "glibc")
  expect_equal(sel$target, "2.31")
})

test_that("macOS and Windows builds are selected by os-arch, not glibc", {
  entry <- list(builds = list(
    "2.39" = list(url = "linux"),
    "macos-arm64" = list(url = "mac-arm"),
    "macos-x86_64" = list(url = "mac-intel"),
    "windows-x86_64" = list(url = "win")
  ))

  ## Apple Silicon prefers the native build.
  local_mocked_bindings(host_build_keys = function() c("macos-arm64", "macos-x86_64"))
  expect_equal(displaceR:::select_build(entry, "v")$target, "macos-arm64")

  ## An Intel Mac can only use the x86_64 build.
  local_mocked_bindings(host_build_keys = function() "macos-x86_64")
  expect_equal(displaceR:::select_build(entry, "v")$target, "macos-x86_64")

  local_mocked_bindings(host_build_keys = function() "windows-x86_64")
  expect_equal(displaceR:::select_build(entry, "v")$target, "windows-x86_64")
})

test_that("an Apple Silicon host falls back to the Intel build under Rosetta", {
  entry <- list(builds = list("macos-x86_64" = list(url = "mac-intel")))
  local_mocked_bindings(host_build_keys = function() c("macos-arm64", "macos-x86_64"))
  expect_equal(displaceR:::select_build(entry, "v")$target, "macos-x86_64")
})

test_that("a platform with no build errors instead of handing back a Linux tarball", {
  ## The bug this guards: selection keyed only on glibc fell through to "oldest
  ## target" on macOS and returned a Linux build, which unpacks cleanly and then
  ## cannot execute -- a confusing way to discover the build does not exist.
  entry <- list(builds = list("2.35" = list(url = "linux"),
                              "2.39" = list(url = "linux2")))
  local_mocked_bindings(host_build_keys = function() c("macos-arm64", "macos-x86_64"))
  expect_error(displaceR:::select_build(entry, "v"),
               "no build for this platform")
  expect_error(displaceR:::select_build(entry, "v"), "DISPLACE_BINARY")
})

test_that("Linux selection ignores os-arch keyed builds", {
  ## A manifest carrying all three platforms must not let a macOS entry be
  ## considered when comparing glibc versions.
  entry <- list(builds = list(
    "2.35" = list(url = "linux"),
    "macos-arm64" = list(url = "mac")
  ))
  local_mocked_bindings(host_build_keys = function() character(0))
  local_mocked_bindings(host_glibc = function() "2.39")
  expect_equal(displaceR:::select_build(entry, "v")$target, "2.35")
})

test_that("version strings sort numerically, not lexically", {
  ## "2.9" must sort below "2.35", which a plain sort() gets backwards.
  expect_equal(displaceR:::sort_versions(c("2.35", "2.9", "2.31")),
               c("2.9", "2.31", "2.35"))
})

test_that("DISPLACE_BINARY overrides everything", {
  fake <- withr_tempfile()
  file.create(fake)
  withr_env(list(DISPLACE_BINARY = fake), {
    expect_equal(displace_path(), normalizePath(fake))
  })
})

test_that("a DISPLACE_BINARY pointing nowhere is an error, not a silent fallback", {
  withr_env(list(DISPLACE_BINARY = "/no/such/displace"), {
    expect_error(displace_path(), "DISPLACE_BINARY")
  })
})

test_that("displace_path returns NA rather than erroring when asked", {
  withr_env(list(DISPLACE_BINARY = "", DISPLACER_CACHE = tempfile()), {
    expect_true(is.na(displace_path(error = FALSE)))
    expect_error(displace_path(), "no DISPLACE binary found")
  })
})

test_that("the cache directory honours DISPLACER_CACHE", {
  withr_env(list(DISPLACER_CACHE = "/custom/cache"), {
    expect_equal(displace_cache_dir(), "/custom/cache")
  })
})

test_that("install_displace explains itself when no binaries are published", {
  ## An empty manifest must produce actionable advice rather than a subscript
  ## error. Stub it: this was written when the shipped manifest happened to be
  ## empty, and once a release was published the same call started reaching out
  ## to GitHub -- a unit test silently became a network test.
  local_mocked_bindings(read_manifest = function() list(default = NULL, versions = list()))
  expect_error(install_displace(), "DISPLACE_BINARY")
})

test_that("uninstall_displace refuses to wipe the whole cache", {
  expect_error(uninstall_displace(""), "refusing")
  expect_error(uninstall_displace(), "refusing")
})

test_that("displace_installed reports what is in the cache", {
  cache <- tempfile()
  dir.create(file.path(cache, "1.6.6-test"), recursive = TRUE)
  file.create(file.path(cache, "1.6.6-test", "displace"))
  writeLines("upstream_sha: deadbeef",
             file.path(cache, "1.6.6-test", "displaceR-install.txt"))

  withr_env(list(DISPLACER_CACHE = cache), {
    inst <- displace_installed()
    expect_equal(nrow(inst), 1L)
    expect_equal(inst$version, "1.6.6-test")
    expect_equal(inst$upstream_sha, "deadbeef")
  })
})

test_that("a rebuilt version is detected as stale, an unchanged one is not", {
  stale <- displaceR:::install_is_stale
  entry <- list(upstream_sha = "aaaa")
  expect_false(stale(list(sha256 = "S1", upstream_sha = "aaaa"), entry, list(sha256 = "s1")))
  expect_true(stale(list(sha256 = "s1"), entry, list(sha256 = "s2")))
  ## No recorded checksum (older install): fall back to the upstream commit.
  expect_true(stale(list(upstream_sha = "bbbb"), entry, list(sha256 = "s1")))
  expect_false(stale(list(upstream_sha = "aaaa"), entry, list(sha256 = "s1")))
  ## Nothing recorded at all is never stale, so old installs are not re-fetched.
  expect_false(stale(list(), entry, list(sha256 = "s1")))

  d <- withr_tempfile("")
  dir.create(d)
  writeLines(c("version: 1.9.6", "sha256: abc", "url: https://x/y: z"),
             file.path(d, "displaceR-install.txt"))
  rec <- displaceR:::read_install_record(d)
  expect_equal(rec$sha256, "abc")
  expect_equal(rec$url, "https://x/y: z")
})
