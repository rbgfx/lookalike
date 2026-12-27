<h1 align="center">Lookalike</h1>

<p align="center">Golden image comparison for Ruby graphics.</p>

<p align="center">
  <a href="https://rubygems.org/gems/lookalike"><img src="https://badge.fury.io/rb/lookalike.svg" alt="Gem Version"></a>
  <a href="https://rubygems.org/gems/lookalike"><img src="https://img.shields.io/gem/dt/lookalike?label=downloads" alt="Downloads"></a>
  <a href="https://www.ruby-lang.org/"><img src="https://img.shields.io/badge/ruby-%3E%3D3.1-CC342D?logo=ruby&amp;logoColor=white" alt="Ruby Version"></a>
  <a href="LICENSE.txt"><img src="https://img.shields.io/badge/license-MIT-750014.svg" alt="License"></a>
</p>

[Features](#features) · [Installation](#installation) · [Quick Start](#quick-start)

***

Lookalike turns rendered images into visual regression tests. It compares Tessel images, file paths, and framebuffer-like objects, then writes actionable diffs for failed snapshots.

## Features

- Channel and YIQ perceptual comparison modes.
- Per-pixel deltas, allowed-pixel limits, bounding boxes, and diff images.
- Regions to ignore for clocks, versions, and other changing content.
- Optional antialiasing detection for cleaner UI and text snapshots.
- RSpec, Minitest, and Test::Unit assertion helpers.
- Snapshot approval flow for local development and CI.
- Comparison of two folders of images from the command line, with an exit status for CI.
- Animations, compared frame by frame.
- HTML reports that list failures first, with an expected/actual overlay slider.

## Installation

Add Lookalike to your Gemfile:

~~~ruby
gem "lookalike"
~~~

Then run:

~~~sh
bundle install
~~~

Or install the released gem:

~~~sh
gem install lookalike
~~~

### Requirements

- Ruby 3.1 or newer.
- Tessel is installed automatically as a runtime dependency.

## Quick Start

~~~ruby
require "lookalike"

actual = Tessel.read("actual.png")
result = Lookalike.compare("expected.png", actual, mode: :channel, max_delta: 1)
abort result.inspect unless result.match?
~~~

### Snapshots in RSpec

~~~ruby
require "lookalike/rspec"

RSpec.describe "the status badge" do
  it "is green after a passing build" do
    badge = Tessel::Image.new(120, 24, fill: "#15803d")
    expect(badge).to match_snapshot("badge/pass")
  end
end
~~~

### Snapshots in Minitest and Test::Unit

Require `lookalike/minitest` or `lookalike/test_unit`. Every test then has
`assert_snapshot`, which takes the same options as `match_snapshot`:

~~~ruby
require "minitest/autorun"
require "lookalike/minitest"

class BadgeTest < Minitest::Test
  def test_pass
    badge = Tessel::Image.new(120, 24, fill: "#15803d")
    assert_snapshot(badge, "badge/pass")
  end
end
~~~

Include `Lookalike::Assertions` yourself to use `assert_snapshot` anywhere else.

### Charts and framebuffers

A snapshot can be any object with a `to_image` method that returns a Tessel image, so
charts and edited images need no file in between:

~~~ruby
require "inkplot"

chart = Inkplot.plot { |plot| plot.line([1, 3, 2]) }
assert_snapshot(chart, "charts/sales")
~~~

Objects with `width`, `height`, and `to_rgba_bytes`, such as the framebuffers of RBGL, work
too.

### Animations

With the [Flipbook](https://github.com/rbgfx/flipbook) gem, compare animations and the paths of GIF and
APNG files. Each frame is compared with the one at the same place, and the limits
apply to each frame. Another number of frames or another speed does not match either:

~~~ruby
require "flipbook"

frames = Array.new(12) { |index| draw_spinner(index) }
assert_snapshot(Flipbook::Animation.new(frames: frames, delays: [0.1] * 12, loop: true), "spinner")
Lookalike.compare("before.gif", "after.gif").animation_change # => "frame 3 of 12"
~~~

The snapshot is an animated PNG file, so it moves in the browser and in the report.
The numbers of frames start at 0, and the diff image shows the first frame that differs.

### Snapshots without a name

Leave out the name to use the one of the test. The examples above would then compare
with `the-status-badge-is-green-after-a-passing-build.png` and `BadgeTest/test_pass.png`:

~~~ruby
expect(badge).to match_snapshot
assert_snapshot(badge)
~~~

A second snapshot of the same test ends with `-2`. A test that you rename needs a new
snapshot, and `lookalike unused` finds the old one.

### From the first run to an approved change

1. The first run writes `test/snapshots/badge/pass.png` and marks the test as
   pending. Look at the image and commit it. With `CI` set, a missing snapshot
   fails instead.
2. Later runs compare with that image. A failure names the expected, actual, and
   difference images in `tmp/lookalike`, which you can keep out of Git.
   `lookalike report` puts them on one HTML page.
3. When the new image is right, run the `lookalike approve` command at the end of
   the failure message and commit the changed snapshot.

~~~sh
lookalike report
lookalike approve badge/pass
lookalike approve --all
lookalike approve --all --snapshots spec/snapshots --output tmp/lookalike
LOOKALIKE_UPDATE=1 bundle exec rake
~~~

`approve --all` skips snapshots that passed. `LOOKALIKE_UPDATE=1` runs the tests
and approves every image, and `LOOKALIKE_UPDATE='badge/*'` only those with a
matching name. Set other directories in the test helper:

~~~ruby
Lookalike.configure do |config|
  config.snapshot_dir = "spec/snapshots"
end
~~~

### Find snapshots without a test

A renamed or deleted test leaves its snapshot behind. `lookalike unused` lists the
snapshots that no test compared. Results stay in the output folder between runs, so
delete it and run all tests first:

~~~sh
rm -r tmp/lookalike
bundle exec rake
lookalike unused --snapshots spec/snapshots
~~~

A test that is skipped also leaves its snapshot in the list, so look at the names
before you delete files. `--exit-code` exits with status 1 when the list is not
empty. A snapshot of another variant is not listed when a test compared its name.

### Compare files

Compare two files without a test suite. `--exit-code` makes the command exit
with status 1 when the images do not match. Mistakes in the command exit with 2:

~~~sh
lookalike diff expected.png actual.png -o diff.png
lookalike diff expected.png actual.png --mode perceptual --threshold 0.05 --exit-code
lookalike diff expected.png actual.png --json
lookalike diff expected.gif actual.gif
~~~

Give two folders to compare their PNG files by name, such as the screenshots of a
browser test before and after a change. `-o` names a folder for the HTML report:

~~~sh
lookalike diff screens/expected screens/actual --max-diff-ratio 0.001 -o tmp/screens --exit-code
~~~

~~~text
changed  home/header.png  1284 differing pixels in 10,10,120,24
missing  login.png
new      signup.png
3 of 48 images differ
tmp/screens/index.html
~~~

A changed pair of screenshots with 1920x1080 pixels takes about half a second. The command compares
up to eight pairs at a time, one for each processor, and `--jobs` changes that number.

A missing or new image counts as a difference. An image that cannot be read is listed as `broken`,
and the exit status is 2. Accept the changed and new images:

~~~sh
lookalike approve --all --output tmp/screens --snapshots screens/expected
~~~

The other limits are `--max-delta`, `--max-diff-pixels`, `--max-diff-ratio`, and
`--ignore-antialiasing`. They match the options of `Lookalike.compare`.

### Review failures from CI

Build the report after the tests and store it with the images. On GitHub Actions,
`if: failure()` runs these steps only when a test failed:

~~~yaml
      - run: bundle exec rake
      - if: failure()
        run: |
          bundle exec lookalike report --embed
          bundle exec lookalike report --markdown >> "$GITHUB_STEP_SUMMARY"
      - if: failure()
        uses: actions/upload-artifact@v7
        with:
          name: lookalike
          path: tmp/lookalike
~~~

Download the artifact from the page of the run and open its `index.html`. `--embed`
writes all images into that file and leaves out snapshots that passed, so you can
also send or store the file alone. `--markdown` prints a table of the snapshots that did not
pass, which GitHub shows on the page of the run.

To accept the new images, approve what did not pass from the downloaded folder:

~~~sh
gh run download RUN_ID --name lookalike --dir downloads/lookalike
lookalike approve --all --output downloads/lookalike
~~~

Add `--snapshots spec/snapshots` when your snapshots are not in `test/snapshots`.

### Limits

A comparison passes when no pixel differs by more than the threshold. Allow a
few pixels with `max_diff_pixels`, or a share of the image with
`max_diff_ratio`. A ratio suits a suite with images of many sizes. The larger of
the two limits applies:

~~~ruby
Lookalike.configure do |config|
  config.max_diff_ratio = 0.001
end

assert_snapshot(badge, "badge/pass", max_diff_ratio: 0.01)
~~~

A failure message shows the ratio that the snapshot needs to pass. An image that
changes its size always fails.

### Ignored regions

Leave out parts that change on every run, such as a clock. Each region is
`[x, y, width, height]` in pixels:

~~~ruby
assert_snapshot(badge, "badge/pass", ignore_regions: [[10, 10, 120, 24]])
~~~

~~~sh
lookalike diff expected.png actual.png --ignore-region 10,10,120,24
~~~

Without the option, `lookalike diff` prints the region that holds all differences
in the same format, so you can copy it.

## Development

~~~sh
bundle install
bundle exec rake verify
~~~

## Contributing

Bug reports and pull requests are welcome at [rbgfx/lookalike](https://github.com/rbgfx/lookalike).

## License

[MIT](LICENSE.txt)
