# Changelog

## [0.8.1] - 2026-12-30

- Print errors of the command also with `RUBYOPT=-W0`, which turns warnings off.
- Reports and `approve --all` find the images in an output folder whose path has brackets or braces, such as `out [1]`. They found none without a word.

## [0.8.0] - 2026-12-28

- Print the version with `lookalike -v` too, as the other commands of rbgfx do.
- Compare animations frame by frame: GIF and APNG files, and `Flipbook::Animation` objects, also as snapshots. Only the first frame of an APNG file was compared, so that a change in another one passed without a word. This needs the flipbook gem, and without it an animated file raises an error.
- Compare two files with the same content in about half the time.
- Show the failed snapshots on the page of a CI run with `lookalike report --markdown >> "$GITHUB_STEP_SUMMARY"`.
- Compare objects with a `to_image` method, such as a chart of Inkplot or a pipeline of Retouch, as in `assert_snapshot(chart)`.
- Write a missing snapshot with `CI=false` or an empty `CI`, which both failed the test as on a CI server.
- Name the option in the message about a wrong `--ignore-region`.
- Add RBS signatures, which were empty.

## [0.7.0] - 2026-12-26

- Compare two folders with up to eight processors. The command used one without `--jobs`.
- Compare folders with names such as `画面.png` where no locale is set, as in cron jobs and containers. The command stopped with an error.
- Go on after an image that cannot be read when `lookalike diff` compares two folders. The list and the report show it as `broken` with the reason, and the exit status is still 2. Until now the command stopped without any result.
- Name the file in the message about an image that cannot be read.
- Name the valid values when an option has an unknown one.
- Compare large images with few changes in half the time. A small change in a screenshot of 1920x1080 pixels takes about 65 ms.
- End without a list of running methods when Ctrl-C stops the command.

## [0.6.0] - 2026-12-26

- `lookalike diff --json` prints the result of two images or two folders for other programs.
- Compare the files of photos upright, as viewers show them. A phone photo and its upright copy had different sizes.
- Run the command with YJIT on Ruby 3.3 or newer. Comparing two screenshots of 1280x800 takes about 30% less time.

## [0.5.0] - 2026-12-25

- Name snapshots after their test when `match_snapshot` and `assert_snapshot` get no name.

## [0.4.0] - 2026-12-25

- Print where images differ with `lookalike diff`, as in `1284 differing pixels in 10,10,120,24`, and in the report. The region has the format of `--ignore-region`.
- Compare images faster in the perceptual mode, which is the default for snapshots. A Full HD screenshot that moved by three pixels takes about 35% less time, and one whose colors all changed a little about 70% less.

## [0.3.0] - 2026-12-25

- Show the number of failed and passed snapshots at the top of a report, both sizes if the size changed, and which side of the slider is the actual image.
- Compare the PNG files of two folders with `lookalike diff EXPECTED ACTUAL`. It lists changed, missing, and new images, `-o` writes a report, and `--exit-code` fails a CI job. Equal files are not decoded, and `--jobs` compares several images at a time in separate processes.
- List the snapshots that no test uses any more with `lookalike unused`.

## [0.2.0] - 2026-12-24

- Speed up comparisons and diff images by checking only the pixels that differ, once.
- Write a separate snapshot when `LOOKALIKE_UPDATE` updates a variant, instead of replacing the shared snapshot.
- Accept symbol snapshot names together with `LOOKALIKE_UPDATE` patterns.
- Remove the diff of an earlier failure once a snapshot passes, and show the expected image of passing snapshots in reports.
- Say that a snapshot is missing in CI instead of reporting a mismatch with no diff.
- Show the full name of nested snapshots in reports.
- Add `require "lookalike/rspec"` with the matcher `match_snapshot`.
- Add `assert_snapshot` to every test with `require "lookalike/minitest"` or `require "lookalike/test_unit"`. An `include` in the test class still works.
- End the message of a failed snapshot with the command that approves it.
- Add `lookalike report --embed` to write one HTML file that holds the images of every snapshot that did not pass.
- Add `ignore_regions:` and `--ignore-region` to leave changing parts of an image out of a comparison.
- Add `max_diff_ratio:` and `--max-diff-ratio` to allow a share of the pixels to differ, and `Result#diff_ratio`.
- Name both image sizes when a snapshot changes size.
- Add comparison options and `--exit-code` to `lookalike diff`.
- Add `--snapshots` and `--output` to `lookalike approve` for projects with their own directories.
- Approve every name given to `lookalike approve`, not only the first.
- Leave passing snapshots alone in `lookalike approve --all`, so they do not drift within the limits.
- Exit with status 2 for command-line mistakes, so `--exit-code` uses 1 only for a difference, and add `--help` and `--version`.
- Report command-line mistakes without a backtrace.
- List failed snapshots first in reports, with their status and difference count.
- Fix image links in reports for a directory with a trailing slash.
- Keep the results of an output directory that was moved, such as one downloaded from CI. `lookalike report` showed no status for it, and `lookalike approve --all` also approved snapshots that had passed.
- Show a new image alone in reports instead of next to a broken link.
- Stop stretching the actual image in reports to the width of an expected image of another size, and shrink both by the same factor in a narrow window.
- Count passing snapshots as assertions in Minitest and Test::Unit.

## [0.1.2] - 2026-09-26

- Count image size differences once and keep snapshot report files distinct.
- Reject non-finite comparison thresholds.

## [0.1.1] - 2026-09-25

- Prevent installation with unsupported major versions of Tessel.

## [0.1.0] - 2026-09-23

- Initial release.
