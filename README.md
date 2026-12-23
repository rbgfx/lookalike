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

For snapshot assertions, include <code>Lookalike::Assertions</code> in the test
context:

~~~ruby
include Lookalike::Assertions

assert_snapshot(render_scene, "home")
~~~

Missing snapshots are pending locally. Approve them with:

~~~sh
LOOKALIKE_UPDATE=1 bundle exec rake
lookalike approve NAME...
lookalike approve --all
lookalike approve --all --snapshots spec/snapshots --output tmp/lookalike
lookalike report tmp/lookalike
~~~

`approve --all` skips snapshots that passed. Set <code>CI</code> to make missing snapshots fail.

Compare two files without a test suite. `--exit-code` makes the command exit
with status 1 when the images do not match. Mistakes in the command exit with 2:

~~~sh
lookalike diff expected.png actual.png -o diff.png
lookalike diff expected.png actual.png --mode perceptual --threshold 0.05 --exit-code
~~~

The other limits are `--max-delta`, `--max-diff-pixels`, `--max-diff-ratio`, and
`--ignore-antialiasing`. They match the options of `Lookalike.compare`.

### Review failures from CI

Run `lookalike report --embed` after the tests. It writes
`tmp/lookalike/index.html` with all images inside the file and leaves out
snapshots that passed, so you can store that one file and open it in a browser:

~~~sh
lookalike report tmp/lookalike --embed
~~~

To accept the new images, download the whole output directory instead and
approve what did not pass:

~~~sh
lookalike report downloads/lookalike
lookalike approve --all --output downloads/lookalike
~~~

### Limits

A comparison passes when no pixel differs by more than the threshold. Allow a
few pixels with `max_diff_pixels`, or a share of the image with
`max_diff_ratio`. A ratio suits a suite with images of many sizes. The larger of
the two limits applies:

~~~ruby
Lookalike.configure do |config|
  config.max_diff_ratio = 0.001
end

assert_snapshot(render_scene, "home", max_diff_ratio: 0.01)
~~~

A failure message shows the ratio that the snapshot needs to pass. An image that
changes its size always fails.

### Ignored regions

Leave out parts that change on every run, such as a clock. Each region is
`[x, y, width, height]` in pixels:

~~~ruby
assert_snapshot(render_scene, "home", ignore_regions: [[10, 10, 120, 24]])
~~~

~~~sh
lookalike diff expected.png actual.png --ignore-region 10,10,120,24
~~~

## Development

~~~sh
bundle install
bundle exec rake verify
~~~

## Contributing

Bug reports and pull requests are welcome at [rbgfx/lookalike](https://github.com/rbgfx/lookalike).

## License

[MIT](LICENSE.txt)
