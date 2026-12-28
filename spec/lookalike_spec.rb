# frozen_string_literal: true

require "bundler"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe Lookalike do
  it "has a version number" do
    expect(Lookalike::VERSION).not_to be nil
  end

  it "compares channels and returns a bounding box" do
    expected = Tessel::Image.new(4, 4, fill: "#000000")
    actual = expected.dup
    actual[2, 1] = [255, 0, 0, 255]

    result = Lookalike.compare(expected, actual, mode: :channel)

    expect(result.match?).to be(false)
    expect(result.diff_pixels).to eq(1)
    expect(result.bounding_box).to eq([2, 1, 1, 1])
  end

  it "darkens the equal pixels of a diff image and marks the others" do
    expected = Tessel::Image.new(3, 4, fill: [90, 60, 31, 255])
    expected[0, 0] = [0, 0, 0, 0]
    actual = expected.dup
    [[1, 1], [2, 1], [0, 3]].each { |x, y| actual[x, y] = [90, 60, 200, 255] }

    picture = Lookalike.compare(expected, actual).diff_image
    marked, equal = 4.times.to_a.product(3.times.to_a).map { |y, x| [[x, y], picture[x, y]] }.partition { |_, color| color.first == 255 }
    expect(marked).to eq([[1, 1], [2, 1], [0, 3]].map { |place| [place, [255, 30, 0, 255]] })
    expect(equal.map(&:last).tally).to eq([0, 0, 0, 255] => 1, [30, 20, 10, 255] => 8)
  end

  it "writes a missing snapshot unless CI is set" do
    outcomes = ["", "false", "true", "1"].map do |ci|
      with_snapshots(ci:) { Lookalike.assert_snapshot(Tessel::Image.new(1, 1), "new") }
    rescue Lookalike::Pending, Lookalike::Mismatch => e
      e.class
    end
    expect(outcomes).to eq([Lookalike::Pending, Lookalike::Pending, Lookalike::Mismatch, Lookalike::Mismatch])
  end

  it "accepts image-like objects" do
    image = Tessel::Image.new(1, 1, fill: "#123456")
    object = Struct.new(:width, :height, :to_rgba_bytes).new(1, 1, image.bytes)

    expect(Lookalike.compare(image, object, mode: :channel).match?).to be(true)

    chart = Struct.new(:width, :height, :to_image).new(9, 9, image)
    expect(Lookalike.compare(image, chart, mode: :channel).match?).to be(true)
    expect { Lookalike.compare(image, 1) }.to raise_error(TypeError, "unsupported image input: Integer")
  end

  it "validates comparison options even for equal or differently sized images" do
    image = Tessel::Image.new(1, 1)
    expect { Lookalike.compare(image, image, mode: :unknown) }.to raise_error(ArgumentError, /unknown comparison mode/)
    expect { Lookalike.compare(image, image, allowed_pixels: -1) }.to raise_error(ArgumentError, /allowed pixels/)
    result = Lookalike.compare(image, Tessel::Image.new(2, 1), mode: :channel)
    expect(result.diff_pixels).to eq(1)
    expect(result.bounding_box).to eq([1, 0, 1, 1])
    expect(result.diff_image.width).to eq(2)
    expect(result.diff_image.height).to eq(1)
  end

  it "rejects non-finite perceptual thresholds" do
    expected = Tessel::Image.new(1, 1, fill: "#000000")
    actual = Tessel::Image.new(1, 1, fill: "#ffffff")
    [Float::NAN, Float::INFINITY].each do |threshold|
      expect { Lookalike.compare(expected, actual, threshold: threshold) }.to raise_error(ArgumentError, /threshold/)
    end
  end

  it "counts each extra pixel once when image dimensions differ" do
    expected = Tessel::Image.new(1, 1, fill: "#ffffff")
    actual = Tessel::Image.new(2, 1, fill: "#ffffff")

    result = Lookalike.compare(expected, actual, mode: :channel)
    expect(result.match?).to be(false)
    expect(result.diff_pixels).to eq(1)
    expect(result.bounding_box).to eq([1, 0, 1, 1])

    transparent = Lookalike.compare(Tessel::Image.new(1, 1), Tessel::Image.new(2, 1), mode: :channel)
    expect(transparent.diff_image[1, 0]).to eq([255, 0, 0, 255])
  end

  it "rejects unsafe snapshot names" do
    expect { Lookalike::Store.new.path("../secret") }.to raise_error(ArgumentError)
    expect { Lookalike::Store.new.output_path("safe", "actual", variant: "../bad") }.to raise_error(ArgumentError)
  end

  it "keeps the real difference count when the allowance permits a match" do
    expected = Tessel::Image.new(2, 1)
    actual = expected.dup
    actual[1, 0] = [1, 0, 0, 0]
    result = Lookalike.compare(expected, actual, mode: :channel, allowed_pixels: 1)
    expect(result.match?).to be(true)
    expect(result.diff_pixels).to eq(1)
  end

  it "creates missing local snapshots and resolves variants" do
    Dir.mktmpdir do |dir|
      previous = Lookalike.config
      previous_ci = ENV.delete("CI")
      config = Lookalike::Config.new
      config.snapshot_dir = File.join(dir, "snapshots")
      config.output_dir = File.join(dir, "output")
      Lookalike.instance_variable_set(:@config, config)
      image = Tessel::Image.new(1, 1, fill: "#123456")
      expect { Lookalike.assert_snapshot(image, "nested/example") }.to raise_error(Lookalike::Pending)
      expect(config.snapshot_dir + "/nested/example.png").to satisfy { |path| File.file?(path) }
      expect(Lookalike.assert_snapshot(image, "nested/example").match?).to be(true)
      expect(Lookalike::Store.new.path("nested/example", variant: :metal)).to eq(config.snapshot_dir + "/nested/example.png")
      Lookalike::Report.new(config.output_dir).write
      expect(JSON.parse(File.read(File.join(config.output_dir, "results.json"))).map { |entry| entry["status"] }).to include("passed")
    ensure
      Lookalike.instance_variable_set(:@config, previous)
      ENV["CI"] = previous_ci if previous_ci
    end
  end

  it "keeps separate report results for nested and underscored snapshot names" do
    Dir.mktmpdir do |directory|
      previous = Lookalike.config
      previous_update = ENV["LOOKALIKE_UPDATE"]
      config = Lookalike::Config.new
      config.snapshot_dir = File.join(directory, "snapshots")
      config.output_dir = File.join(directory, "output")
      Lookalike.instance_variable_set(:@config, config)
      ENV["LOOKALIKE_UPDATE"] = "1"
      image = Tessel::Image.new(1, 1)
      %w[a/b a_b].each { |name| Lookalike.assert_snapshot(image, name) }

      Lookalike::Report.new(config.output_dir).write
      names = JSON.parse(File.read(File.join(config.output_dir, "results.json"))).map { |entry| entry.fetch("name") }
      expect(names.sort).to eq(%w[a/b a_b])
    ensure
      Lookalike.instance_variable_set(:@config, previous)
      ENV["LOOKALIKE_UPDATE"] = previous_update
    end
  end

  it "updates the snapshot of a variant without replacing the shared snapshot" do
    with_snapshots(update: "1") do |config|
      red = Tessel::Image.new(1, 1, fill: "#ff0000")
      blue = Tessel::Image.new(1, 1, fill: "#0000ff")
      Lookalike.assert_snapshot(red, "scene")
      Lookalike.assert_snapshot(blue, "scene", variant: :metal)

      ENV.delete("LOOKALIKE_UPDATE")
      expect(Lookalike.assert_snapshot(red, "scene").match?).to be(true)
      expect(Lookalike.assert_snapshot(blue, "scene", variant: :metal).match?).to be(true)
      expect(Dir.children(config.snapshot_dir)).to contain_exactly("scene.png", "scene@metal.png")
    end
  end

  it "matches update patterns against symbol names" do
    with_snapshots(update: "sce*") do
      expect(Lookalike.assert_snapshot(Tessel::Image.new(1, 1), :scene).match?).to be(true)
    end
  end

  it "removes the diff of an earlier failure once the snapshot passes" do
    with_snapshots do |config|
      image = Tessel::Image.new(1, 1, fill: "#ff0000")
      expect { Lookalike.assert_snapshot(image, "scene") }.to raise_error(Lookalike::Pending)
      expect { Lookalike.assert_snapshot(Tessel::Image.new(1, 1), "scene") }.to raise_error(Lookalike::Mismatch)
      diff = File.join(config.output_dir, "scene.diff.png")
      expect(File.file?(diff)).to be(true)

      Lookalike.assert_snapshot(image, "scene")
      expect(File.file?(diff)).to be(false)
      expect(Tessel.read(File.join(config.output_dir, "scene.expected.png")).bytes).to eq(image.bytes)
      expect(File.read(Lookalike::Report.new(config.output_dir).write)).not_to include("scene.diff.png")
    end
  end

  it "says that a snapshot is missing in CI" do
    with_snapshots(ci: "1") do
      expect { Lookalike.assert_snapshot(Tessel::Image.new(1, 1), "scene") }.to raise_error(Lookalike::Mismatch) { |error|
        expect(error.message).to start_with("Snapshot missing: scene\n")
        expect(error.diff_path).to be_nil
      }
    end
  end

  it "names the command that approves a failed snapshot" do
    with_snapshots(update: "1") do |config|
      Lookalike.assert_snapshot(Tessel::Image.new(2, 2, fill: "#ffffff"), "ui/two words")
      ENV.delete("LOOKALIKE_UPDATE")
      changed = Tessel::Image.new(2, 2, fill: "#000000")
      expect { Lookalike.assert_snapshot(changed, "ui/two words", variant: :dark) }.to raise_error(Lookalike::Mismatch) { |error|
        command = error.message[/to approve  : lookalike (.+)/, 1].shellsplit
        expect(command).to eq(["approve", "ui/two words@dark", "--snapshots", config.snapshot_dir, "--output", config.output_dir])
        expect(run_cli(*command).last).to eq(0)
      }
      expect(Lookalike.assert_snapshot(changed, "ui/two words", variant: :dark)).to be_match
    end
    error = Lookalike::Mismatch.new("home", result: nil, actual_path: "tmp/lookalike/home.actual.png", missing: true)
    expect(error.message).to end_with("  to approve  : lookalike approve home")
  end

  {
    "rspec" => ['RSpec.describe("scene") { it("draws") { expect(IMAGE).to match_snapshot("scene", max_delta: 1) } }', ["1 pending", "1 example, 0 failures", "1 example, 1 failure"]],
    "minitest" => ['require "minitest/autorun"; class SceneTest < Minitest::Test; def test_draws = assert_snapshot(IMAGE, "scene"); end', ["1 skips", "1 assertions, 0 failures", "1 failures"]],
    "test_unit" => ['class SceneTest < Test::Unit::TestCase; def test_draws = assert_snapshot(IMAGE, "scene"); end', ["1 pendings", "1 assertions, 0 failures", "1 failures"]]
  }.each do |framework, (suite, summaries)|
    it "adds snapshot assertions to #{framework} when its file is required" do
      Dir.mktmpdir do |directory|
        script = File.join(directory, "scene_spec.rb")
        File.write(script, "require 'lookalike/#{framework}'\nIMAGE = Tessel::Image.new(2, 2, fill: ENV.fetch('COLOR'))\n#{suite}\n")
        command = framework == "rspec" ? ["-rrspec/autorun"] : []
        outputs = ["#ffffff", "#ffffff", "#000000"].map do |color|
          environment = { "COLOR" => color, "CI" => nil, "LOOKALIKE_UPDATE" => nil }
          Bundler.with_unbundled_env do
            Open3.capture2e(environment, RbConfig.ruby, *$LOAD_PATH.map { |path| "-I#{path}" }, *command, script, chdir: directory).first
          end
        end

        outputs.zip(summaries).each { |output, summary| expect(output).to include(summary) }
        expect(outputs.last).to include("to approve  : lookalike approve scene")
      end
    end
  end

  {
    "rspec" => ['RSpec.describe("The badge") { it("is green: 100%, \u7dd1") { 2.times { expect(IMAGE).to match_snapshot(max_delta: 1) } } }', "The-badge-is-green-100-\u7dd1"],
    "minitest" => ['require "minitest/autorun"; module UI; class BadgeTest < Minitest::Test; def test_pass = 2.times { assert_snapshot(IMAGE) }; end; end', "UI-BadgeTest/test_pass"],
    "test_unit" => ['class BadgeTest < Test::Unit::TestCase; def test_pass = 2.times { assert_snapshot(IMAGE) }; end', "BadgeTest/test_pass"]
  }.each do |framework, (suite, name)|
    it "names snapshots after the test in #{framework}" do
      Dir.mktmpdir do |directory|
        script = File.join(directory, "badge_spec.rb")
        File.write(script, "require 'lookalike/#{framework}'\nIMAGE = Tessel::Image.new(2, 2, fill: '#ffffff')\n#{suite}\n")
        command = framework == "rspec" ? ["-rrspec/autorun"] : []
        output = Bundler.with_unbundled_env do
          Open3.capture2e({ "CI" => nil, "LOOKALIKE_UPDATE" => "1" }, RbConfig.ruby, *$LOAD_PATH.map { |path| "-I#{path}" }, *command, script, chdir: directory).first
        end

        files = Dir.glob("**/*.png", base: File.join(directory, "test/snapshots")).map { |file| file.encode("UTF-8").unicode_normalize }
        expect(files).to contain_exactly("#{name}.png", "#{name}-2.png"), output
      end
    end
  end

  it "asks for a snapshot name when the test has a very long one" do
    test = Class.new { include Lookalike::Assertions }.new
    allow(RSpec).to receive(:current_example).and_return(double(full_description: "long " * 60))
    expect { test.assert_snapshot(Tessel::Image.new(1, 1)) }.to raise_error(ArgumentError, /pass a snapshot name/)
  end

  it "ignores differences inside chosen regions" do
    expected = Tessel::Image.new(6, 4, fill: "#ffffff")
    actual = expected.dup.fill_rect(1, 1, 2, 2, "#000000")

    result = Lookalike.compare(expected, actual, ignore_regions: [[1, 1, 2, 1], [-3, 2, 6, 9]])
    expect([result.match?, result.diff_pixels]).to eq([true, 0])
    expect(result.actual.bytes).to eq(actual.bytes)
    partly = Lookalike.compare(expected, actual, ignore_regions: [[0, 0, 6, 2]])
    expect([partly.match?, partly.bounding_box]).to eq([false, [1, 2, 2, 1]])
    expect(Lookalike.compare(expected, Tessel::Image.new(6, 5, fill: "#ffffff"), ignore_regions: [[0, 0, 6, 5]]).diff_pixels).to eq(6)
    [[[1, 1, 2]], [[0, 0, 0, 4]], [[0, 0, 1.5, 4]], [0, 0, 1, 4]].each do |regions|
      expect { Lookalike.compare(expected, actual, ignore_regions: regions) }.to raise_error(ArgumentError, /regions/)
    end

    Dir.mktmpdir do |directory|
      paths = { "a.png" => expected, "b.png" => actual }.map { |name, image| image.write(File.join(directory, name)) }
      expect(run_cli("diff", *paths, "--exit-code", "--ignore-region", "1,1,2,1", "--ignore-region", "1,2,1,1")).to eq(["1 differing pixels in 2,2,1,1\n", 1])
      expect(run_cli("diff", *paths, "--ignore-region", "1,1,2")).to eq(["lookalike: invalid argument: --ignore-region 1,1,2\n", 2])
    end
  end

  it "reads two files with the same content only once" do
    Dir.mktmpdir do |directory|
      paths = %w[a.png b.png c.png].map { |name| File.join(directory, name) }
      paths.zip(%w[#336699 #336699 #336698]) { |path, color| Tessel::Image.new(8, 4, fill: color).write(path) }
      allow(Tessel).to receive(:read).and_call_original

      result = Lookalike.compare(paths[0], Pathname(paths[1]))
      expect([result.match?, result.diff_pixels, result.actual.width]).to eq([true, 0, 8])
      expect(Tessel).to have_received(:read).once
      expect(Lookalike.compare(paths[0], paths[2], mode: :channel).diff_pixels).to eq(32)
      expect { Lookalike.compare(paths[0], "#{paths[1]}.missing") }.to raise_error(Errno::ENOENT)
    end
  end

  it "compares the file of a photo upright" do
    skip "needs Tessel 0.4" unless Tessel::Image.method_defined?(:upright)

    Dir.mktmpdir do |directory|
      # A red and a blue pixel side by side, which the Exif data turns by 90 degrees.
      png = Tessel::PNG.encode(Tessel::Image.from_rgba(2, 1, [255, 0, 0, 255, 0, 0, 255, 255].pack("C*")))
      exif = "MM\0*".b + [8, 1, 0x112, 3, 1, 6, 0].pack("NnnnNnn")
      chunk = [exif.bytesize].pack("N") + "eXIf" + exif + [Zlib.crc32("eXIf".b + exif)].pack("N")
      path = File.join(directory, "photo.png")
      File.binwrite(path, png.byteslice(0, 33) + chunk + png.byteslice(33..))

      expect(Lookalike.compare(path, Tessel::Image.from_rgba(1, 2, [255, 0, 0, 255, 0, 0, 255, 255].pack("C*"))).match?).to be(true)
    end
  end

  it "allows a share of the pixels to differ, whatever the image size" do
    changed = ->(scale) { [Tessel::Image.new(10 * scale, 10 * scale), Tessel::Image.new(10 * scale, 10 * scale).fill_rect(0, 0, 10 * scale, scale, "#ff0000")] }

    [1, 3].each do |scale|
      images = changed.call(scale)
      expect(Lookalike.compare(*images, max_diff_ratio: 0.1).match?).to be(true)
      expect(Lookalike.compare(*images, max_diff_ratio: 0.099).match?).to be(false)
      expect(Lookalike.compare(*images).diff_ratio).to eq(0.1)
    end
    expect(Lookalike.compare(*changed.call(1), max_diff_ratio: 0.01, max_diff_pixels: 10).match?).to be(true)
    twenty_nine = Tessel::Image.new(100, 1).fill_rect(0, 0, 29, 1, "#ff0000")
    expect(Lookalike.compare(Tessel::Image.new(100, 1), twenty_nine, max_diff_ratio: 0.29).match?).to be(true)
    wider = Lookalike.compare(Tessel::Image.new(4, 1), Tessel::Image.new(5, 1), max_diff_ratio: 1)
    expect([wider.match?, wider.diff_ratio]).to eq([false, 0.2])
    expect(Lookalike.compare(Tessel::Image.new(0, 0), Tessel::Image.new(0, 0)).diff_ratio).to eq(0.0)
    [-0.1, 1.1, Float::NAN].each { |ratio| expect { Lookalike.compare(*changed.call(1), max_diff_ratio: ratio) }.to raise_error(ArgumentError, /between 0 and 1/) }
  end

  it "applies a ratio from the configuration and the command line, and reports one that passes" do
    with_snapshots(update: "1") do |config|
      Lookalike.assert_snapshot(Tessel::Image.new(30, 10), "scene")
      ENV.delete("LOOKALIKE_UPDATE")
      changed = Tessel::Image.new(30, 10).fill_rect(0, 0, 4, 1, "#ff0000")
      expect { Lookalike.assert_snapshot(changed, "scene") }.to raise_error(Lookalike::Mismatch) { |error|
        ratio = error.message[/diff ratio  : (\S+)/, 1]
        expect(Float(ratio)).to be_within(0.0001).of(4 / 300.0)
        config.max_diff_ratio = Float(ratio)
      }
      expect(Lookalike.assert_snapshot(changed, "scene").match?).to be(true)

      paths = %w[expected actual].map { |kind| File.join(config.output_dir, "scene.#{kind}.png") }
      expect(run_cli("diff", *paths, "--exit-code", "--max-diff-ratio", "0.02").last).to eq(0)
      expect(run_cli("diff", *paths, "--exit-code", "--max-diff-ratio", "0.01").last).to eq(1)
    end
  end

  it "names both sizes when an image changes size" do
    with_snapshots do |config|
      expect { Lookalike.assert_snapshot(Tessel::Image.new(3, 2), "scene") }.to raise_error(Lookalike::Pending)
      expect { Lookalike.assert_snapshot(Tessel::Image.new(3, 4), "scene") }.to raise_error(Lookalike::Mismatch, /expected 3x2, actual 3x4/)
      images = [File.join(config.snapshot_dir, "scene.png"), File.join(config.output_dir, "scene.actual.png")]
      expect(run_cli("diff", *images).first).to eq("6 differing pixels in 0,2,3,2 (expected 3x2, actual 3x4)\n")
    end
  end

  it "compares two files from the command line with a chosen mode and exit status" do
    Dir.mktmpdir do |directory|
      expected = File.join(directory, "expected.png")
      actual = File.join(directory, "actual.png")
      Tessel::Image.new(2, 1, fill: [100, 100, 100, 255]).write(expected)
      Tessel::Image.new(2, 1, fill: [102, 100, 100, 255]).write(actual)

      expect(run_cli("diff", expected, actual)).to eq(["2 differing pixels in 0,0,2,1\n", 0])
      expect(run_cli("diff", expected, actual, "--exit-code")).to eq(["2 differing pixels in 0,0,2,1\n", 1])
      expect(run_cli("diff", expected, actual, "--exit-code", "--max-delta", "2")).to eq(["0 differing pixels\n", 0])
      expect(run_cli("diff", "--mode", "perceptual", "--exit-code", expected, actual)).to eq(["0 differing pixels\n", 0])
      expect(run_cli("diff", expected, actual, "--exit-code", "--max-diff-pixels", "2").last).to eq(0)
      output, status = run_cli("diff", expected, actual, "--json", "--exit-code")
      expect([JSON.parse(output), status]).to eq([{ "match" => false, "diff_pixels" => 2, "diff_ratio" => 1.0, "max_delta" => 2, "bounding_box" => [0, 0, 2, 1],
                                                    "mode" => "channel", "size_change" => nil }, 1])
      folders = %w[old new].map { |name| File.join(directory, name).tap { |folder| Dir.mkdir(folder) } }
      %w[a b].each { |name| FileUtils.cp(expected, File.join(folders[0], "#{name}.png")) }
      FileUtils.cp(expected, File.join(folders[1], "a.png"))
      output, status = run_cli("diff", *folders, "--json", "--exit-code")
      expect([JSON.parse(output), status]).to eq([{ "images" => 2, "differing" => [{ "name" => "b.png", "status" => "missing", "diff_pixels" => 2, "size_change" => nil, "bounding_box" => [0, 0, 2, 1] }] }, 1])
      expect(JSON.parse(run_cli("diff", folders[0], folders[0], "--json").first)).to eq("images" => 2, "differing" => [])
      output, status = run_cli("diff", expected, File.join(directory, "missing.png"))
      expect([output.lines.length, output.start_with?("lookalike: "), status]).to eq([1, true, 2])
      expect(run_cli("diff", expected).first).to start_with("usage:")
    end
  end

  it "compares two folders from the command line and accepts the new images" do
    Dir.mktmpdir do |directory|
      expected, actual, output = %w[expected actual actual/report].map { |name| File.join(directory, name) }
      image = ->(folder, name, color, width: 8) do
        path = File.join(folder, name)
        FileUtils.mkdir_p(File.dirname(path))
        Tessel::Image.new(width, 4, fill: color).write(path)
      end
      image.call(expected, "same.png", "#336699")
      image.call(actual, "same.png", "#336699")
      image.call(expected, "home/header.png", "#336699")
      image.call(actual, "home/header.png", "#996633")
      image.call(expected, "wide.png", "#336699")
      image.call(actual, "wide.png", "#336699", width: 9)
      image.call(expected, "near.png", "#336699")
      image.call(actual, "near.png", "#336698")
      image.call(expected, "old.png", "#336699")
      image.call(actual, "added.png", "#336699")
      compare = ["diff", expected, actual, "--max-delta", "1", "-o", output, "--exit-code"]
      lines = ["new      added.png", "changed  home/header.png  32 differing pixels in 0,0,8,4", "missing  old.png",
               "changed  wide.png  4 differing pixels in 8,0,1,4 (expected 8x4, actual 9x4)", "4 of 6 images differ", "#{output}/index.html"]

      2.times do
        text, status = run_cli(*compare)
        expect([text.lines(chomp: true), status]).to eq([lines, 1])
      end
      report = File.read(File.join(output, "index.html"))
      expect(report.scan(/<h2>(.*?)<\/h2>/).flatten).to eq(%w[added home/header old wide])
      expect(report).to include("no actual image", "no expected image yet", "home/header.diff.png")
      expect(report).to match(/<h1>4 failed, \d passed<\/h1>/)
      expect(report).to include("4 differing pixels in 8,0,1,4 (expected 8x4, actual 9x4)", "<label>actual <input type='range'")
      expect(report.scan(/src='(.*?)'/).flatten).to all(satisfy { |source| File.file?(File.join(output, source)) })

      run_cli("approve", "--all", "--output", output, "--snapshots", expected)
      File.delete(File.join(expected, "old.png"))
      expect(run_cli(*compare).first.lines(chomp: true)).to eq(["0 of 5 images differ", "#{output}/index.html"])
      expect(File.read(File.join(output, "index.html"))).to include("Every snapshot passed.")
    end
  end

  it "compares the images of two folders in several processes with the same result" do
    Dir.mktmpdir do |directory|
      expected, actual = %w[expected actual].map { |name| File.join(directory, name).tap { |path| FileUtils.mkdir_p(path) } }
      7.times do |index|
        Tessel::Image.new(8, 4, fill: "#336699").write(File.join(expected, "#{index}.png")) unless index == 5
        Tessel::Image.new(8, 4, fill: [0x33, 0x66, 0x99 + index / 2 * 20, 255]).write(File.join(actual, "#{index}.png")) unless index == 4
      end
      runs = [1, 3, 20].map do |jobs|
        output = File.join(directory, "report-#{jobs}")
        text, status = run_cli("diff", expected, actual, "-o", output, "--jobs", jobs.to_s, "--exit-code")
        files = Dir.glob("**/*.{html,png}", base: output).sort.to_h { |name| [name, File.binread(File.join(output, name))] }
        [text.sub(output, ""), status, files]
      end
      expect(runs[0][0].lines(chomp: true)).to eq(["changed  2.png  32 differing pixels in 0,0,8,4", "changed  3.png  32 differing pixels in 0,0,8,4", "missing  4.png",
                                                   "new      5.png", "changed  6.png  32 differing pixels in 0,0,8,4", "5 of 7 images differ", "/index.html"])
      expect(runs[1..]).to all(eq(runs[0]))

      File.write(File.join(actual, "3.png"), "broken")
      broken = "broken   3.png  #{actual}/3.png: unknown image format"
      [1, 3].each do |jobs|
        output = File.join(directory, "broken-#{jobs}")
        text, status = run_cli("diff", expected, actual, "-o", output, "--jobs", jobs.to_s)
        expect([text.lines(chomp: true), status]).to eq([[runs[0][0].lines(chomp: true)[0], broken, *runs[0][0].lines(chomp: true)[2..5], "#{output}/index.html"], 2])
        expect(File.read(File.join(output, "index.html"))).to include("1 broken, 4 failed", "<h2>3</h2><p>broken, #{actual}/3.png: unknown image format</p>")
        expect(run_cli("approve", "--all", "--output", output, "--snapshots", File.join(directory, "approved-#{jobs}")).first.scan(/\d+(?=\.png)/)).to eq(%w[2 5 6])
      end
      entry = JSON.parse(run_cli("diff", expected, actual, "--json").first)["differing"].find { |image| image["name"] == "3.png" }
      expect(entry).to include("status" => "broken", "error" => "#{actual}/3.png: unknown image format")
      expect(run_cli("diff", expected, actual, "--jobs", "0")).to eq(["lookalike: jobs must be a positive integer\n", 2])
    end
  end

  it "rejects folders that it cannot compare" do
    Dir.mktmpdir do |directory|
      images, empty = %w[images empty].map { |name| File.join(directory, name).tap { |path| Dir.mkdir(path) } }
      Tessel::Image.new(2, 2).write(File.join(images, "a.png"))

      { [empty, empty] => /no PNG files/, [images, File.join(images, "a.png")] => /not a folder/, [images, images, "--threshold", "-1"] => /threshold/,
        [images, images, "-o", directory] => /output must not be/ }.each do |arguments, message|
        output, status = run_cli("diff", *arguments)
        expect(output).to match(message)
        expect(status).to eq(2)
      end
      Dir.mkdir(File.join(directory, "broken"))
      File.write(File.join(directory, "broken", "a.png"), "not an image")
      expect(run_cli("diff", images, File.join(directory, "broken"))).to eq(["broken   a.png  #{directory}/broken/a.png: unknown image format\n1 of 1 images differ\n", 2])
      expect(run_cli("diff", File.join(images, "a.png"), File.join(directory, "broken", "a.png"))).to eq(["lookalike: #{directory}/broken/a.png: unknown image format\n", 2])
    end
  end

  it "approves snapshots in chosen directories from the command line" do
    Dir.mktmpdir do |directory|
      snapshots = File.join(directory, "spec", "snapshots")
      output = File.join(directory, "out [1]")
      FileUtils.mkdir_p(File.join(output, "nested"))
      image = Tessel::Image.new(1, 1, fill: "#ff0000")
      image.write(File.join(output, "nested", "a.actual.png"))
      image.write(File.join(output, "b@metal.actual.png"))

      expect(run_cli("approve", "--all", "--snapshots", snapshots, "--output", output).last).to eq(0)
      approved = Dir[File.join(snapshots, "**", "*.png")].map { |path| path.delete_prefix("#{snapshots}/") }
      expect(approved).to contain_exactly("nested/a.png", "b@metal.png")
      expect(run_cli("approve").first).to start_with("usage:")
    end
  end

  it "lists the snapshots that no test compared" do
    Dir.mktmpdir do |directory|
      snapshots, output = %w[snapshots output].map { |name| File.join(directory, name) }
      command = ["unused", "--snapshots", snapshots, "--output", output, "--exit-code"]
      image = Tessel::Image.new(1, 1)
      %w[badge/pass badge/pass@linux badge/old badge/old@linux].each do |name|
        path = File.join(snapshots, "#{name}.png")
        FileUtils.mkdir_p(File.dirname(path))
        image.write(path)
      end
      expect(run_cli(*command)).to eq(["lookalike: no results in #{output}, run the tests first\n", 2])

      result = Lookalike.compare(image, image)
      report = Lookalike::Report.new(output)
      report.record("badge/pass", result, status: "passed", variant: "macos", expected_path: "", actual_path: "")
      expect(run_cli(*command)).to eq(["#{snapshots}/badge/old.png\n#{snapshots}/badge/old@linux.png\n", 1])

      report.record("badge/old", result, status: "passed", expected_path: "", actual_path: "")
      expect(run_cli(*command)).to eq(["", 0])
    end
  end

  it "approves every named snapshot, and with --all only those that did not pass" do
    with_snapshots do |config|
      image = Tessel::Image.new(1, 1, fill: "#646464")
      %w[close far].each { |name| expect { Lookalike.assert_snapshot(image, name) }.to raise_error(Lookalike::Pending) }
      Lookalike.assert_snapshot(Tessel::Image.new(1, 1, fill: "#656565"), "close")
      expect { Lookalike.assert_snapshot(Tessel::Image.new(1, 1, fill: "#ff0000"), "far") }.to raise_error(Lookalike::Mismatch)
      directories = ["--snapshots", config.snapshot_dir, "--output", config.output_dir]
      snapshot = ->(name) { Tessel.read(File.join(config.snapshot_dir, "#{name}.png"))[0, 0].first }

      expect(run_cli("approve", "--all", *directories).last).to eq(0)
      expect([snapshot.call("close"), snapshot.call("far")]).to eq([100, 255])
      expect(run_cli("approve", "far", "close", *directories).last).to eq(0)
      expect(snapshot.call("close")).to eq(101)
    end
  end

  it "keeps usage mistakes apart from a difference in the exit status" do
    expect(run_cli("diff", "only-one.png", "--exit-code").last).to eq(2)
    expect(run_cli("unknown").last).to eq(2)
    expect(run_cli("--help")).to match([start_with("usage:"), 0])
    expect(run_cli("--version")).to eq(["#{Lookalike::VERSION}\n", 0])
    expect(run_cli("-v")).to eq(run_cli("--version"))
  end

  it "lists failures first in reports with their status and difference" do
    with_snapshots(update: "1") do |config|
      image = Tessel::Image.new(2, 1, fill: "#ff0000")
      %w[a/passing b/failing].each { |name| Lookalike.assert_snapshot(image, name) }
      ENV.delete("LOOKALIKE_UPDATE")
      Lookalike.assert_snapshot(image, "a/passing")
      expect { Lookalike.assert_snapshot(Tessel::Image.new(2, 1), "b/failing") }.to raise_error(Lookalike::Mismatch)

      html = File.read(Lookalike::Report.new(config.output_dir).write)
      expect(html.scan(%r{<h2>(.*?)</h2><p>(.*?)</p>})).to eq([["b/failing", "failed, 2 differing pixels in 0,0,2,1"], ["a/passing", "passed, 0 differing pixels"]])
    end
  end

  it "scales report images of different sizes by the same factor" do
    Dir.mktmpdir do |directory|
      { expected: [200, 100], actual: [50, 120] }.each { |kind, size| Tessel::Image.new(*size).write(File.join(directory, "page.#{kind}.png")) }
      %w[expected actual].each { |kind| File.write(File.join(directory, "cut.#{kind}.png"), "") }
      html = File.read(Lookalike::Report.new(directory).write)

      expect(html).to match(/max-width:100%[^}]*}\.compare img/)
      box, *images = html[%r{<div class='compare'[^>]*>.*?page.*?</div>}].scan(/style='width:([^']+)'/).flatten.last(3)
      expect([box, *images]).to eq(["200px", "100.0%", "25.0%"])
    end
  end

  it "keeps the results of an output directory that was moved, as after a download from CI" do
    with_snapshots(update: "1") do |config|
      image = Tessel::Image.new(2, 1, fill: "#646464")
      Lookalike.assert_snapshot(image, "close", variant: :metal)
      Lookalike.assert_snapshot(image, "far")
      ENV.delete("LOOKALIKE_UPDATE")
      Lookalike.assert_snapshot(Tessel::Image.new(2, 1, fill: "#656565"), "close", variant: :metal)
      expect { Lookalike.assert_snapshot(Tessel::Image.new(2, 1), "far") }.to raise_error(Lookalike::Mismatch)
      moved = "#{config.output_dir} [from] {ci}"
      File.rename(config.output_dir, moved)

      html = File.read(Lookalike::Report.new(moved).write)
      expect(html.scan(%r{<h2>(.*?)</h2><p>(\w+)})).to eq([%w[far failed], %w[close@metal passed]])
      expect(run_cli("approve", "--all", "--snapshots", config.snapshot_dir, "--output", moved)).to eq(["#{config.snapshot_dir}/far.png\n", 0])
    end
  end

  it "shows a new image alone in reports, without a link to a missing file" do
    with_snapshots(ci: "1") do |config|
      expect { Lookalike.assert_snapshot(Tessel::Image.new(1, 1), "new") }.to raise_error(Lookalike::Mismatch)
      html = File.read(Lookalike::Report.new(config.output_dir).write)

      images = html.scan(/<img[^>]*src='([^']+)'/).flatten
      expect(images).to eq(["new.actual.png"])
      expect(html).to include("no expected image")
      expect(html).not_to include("type='range'")
    end
  end

  it "writes a report in one file with the snapshots that need a review" do
    with_snapshots(update: "1") do |config|
      image = Tessel::Image.new(2, 1, fill: "#ff0000")
      %w[pages/good pages/bad].each { |name| Lookalike.assert_snapshot(image, name) }
      ENV.delete("LOOKALIKE_UPDATE")
      Lookalike.assert_snapshot(image, "pages/good")
      changed = Tessel::Image.new(2, 1, fill: "#0000ff")
      expect { Lookalike.assert_snapshot(changed, "pages/bad") }.to raise_error(Lookalike::Mismatch) { |error|
        output, status = run_cli("report", "--embed", config.output_dir)
        expect([output, status]).to eq(["#{config.output_dir}/index.html\n", 0])
        html = File.read(output.chomp)
        images = html.scan(/<img[^>]*src='data:image\/png;base64,([^']+)'/).map { |(data)| Tessel.decode(data.unpack1("m0")).bytes }
        expect(images).to eq([image.bytes, changed.bytes, error.result.diff_image.bytes])
        expect(html.scan("<img").length).to eq(3)
        expect(html).not_to include("pages/good")
      }

      Lookalike.assert_snapshot(image, "pages/bad")
      expect(File.read(Lookalike::Report.new(config.output_dir).write(embed: true))).to include("Every snapshot passed.")
    end
  end

  it "prints a table of the snapshots that did not pass" do
    with_snapshots(update: "1") do |config|
      image = Tessel::Image.new(4, 1, fill: "#ff0000")
      %w[pages/good pages/a|b].each { |name| Lookalike.assert_snapshot(image, name) }
      ENV.delete("LOOKALIKE_UPDATE")
      Lookalike.assert_snapshot(image, "pages/good")
      expect(Lookalike::Report.new(config.output_dir).to_markdown.lines.first).to eq("### Snapshots: 1 passed, 1 updated\n")
      changed = image.dup.tap { |copy| copy[1, 0] = "#0000ff" }
      expect { Lookalike.assert_snapshot(changed, "pages/a|b") }.to raise_error(Lookalike::Mismatch) {
        output, status = run_cli("report", "--markdown", config.output_dir)
        expect([output, status]).to eq([<<~MARKDOWN, 0])
          ### Snapshots: 1 failed, 1 passed

          | Snapshot | Status | Difference |
          | --- | --- | --- |
          | pages/a\\|b | failed | 1 pixels (25.00%) in 1,0,1,1 |
        MARKDOWN
      }
      File.delete(File.join(config.output_dir, "pages/a|b.expected.png"))
      expect(Lookalike::Report.new(config.output_dir).to_markdown).to include("| failed | no expected image |")
    end
    expect(Lookalike::Report.new("no/such/folder").to_markdown).to eq("### Snapshots: no results\n")
  end

  it "writes relative report paths for a directory with a trailing slash" do
    Dir.mktmpdir do |directory|
      Tessel::Image.new(1, 1).write(File.join(directory, "sample.actual.png"))
      html = File.read(Lookalike::Report.new("#{directory}/").write)
      expect(html).to include("src='sample.actual.png'")
      expect(html).not_to include(directory)

      snapshots = File.join(directory, "snapshots")
      expect(run_cli("approve", "--all", "--snapshots", snapshots, "--output", "#{directory}/").last).to eq(0)
      expect(Dir.children(snapshots)).to eq(["sample.png"])
    end
  end

  it "counts a passing snapshot as an assertion of the test framework" do
    test_case = Class.new do
      include Lookalike::Assertions
      attr_reader :assertions

      def assert(value) = @assertions = @assertions.to_i + (value ? 1 : 0)
    end.new

    with_snapshots(update: "1") do
      expect(test_case.assert_snapshot(Tessel::Image.new(1, 1), "scene").match?).to be(true)
      expect(test_case.assertions).to eq(1)
    end
  end

  it "ignores only intermediate antialiasing pixels on a contrasting edge" do
    expected = Tessel::Image.new(3, 1, fill: "#ffffff")
    actual = expected.dup
    expected[0, 0] = [0, 0, 0, 255]
    expected[1, 0] = [128, 128, 128, 255]
    actual[0, 0] = [0, 0, 0, 255]
    expect(Lookalike.compare(expected, actual, threshold: 0.1).match?).to be(false)
    ignored = Lookalike.compare(expected, actual, threshold: 0.1, ignore_antialiasing: true)
    expect(ignored.match?).to be(true)
    expect(ignored.diff_image[1, 0]).to eq([255, 220, 0, 255])

    expected[1, 0] = [0, 0, 0, 255]
    expect(Lookalike.compare(expected, actual, threshold: 0.1, ignore_antialiasing: true).match?).to be(false)
  end

  it "writes a self-contained report with relative nested image paths" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "nested", "sample.actual.png")
      FileUtils.mkdir_p(File.dirname(path))
      Tessel::Image.new(1, 1).write(path)
      Tessel::Image.new(1, 1).write(path.sub("actual", "expected"))
      html = File.read(Lookalike::Report.new(dir).write)
      expect(html).to include("nested/sample.actual.png", "nested/sample.expected.png", "type='range'", "clipPath")
    end
  end

  it "names a missing image in the command" do
    Dir.mktmpdir do |directory|
      paths = %w[a.png b.png].map { |name| File.join(directory, name) }

      expect(run_cli("diff", *paths)).to eq(["lookalike: No such file or directory - #{paths[0]}\n", 2])
    end
  end

  it "reads names in any script from the command line without a locale" do
    Dir.mktmpdir do |directory|
      folders = %w[前 後].map { |name| File.join(directory, name).tap { |folder| Dir.mkdir(folder) } }
      folders.zip(%w[#000000 #ffffff]) { |folder, color| Tessel::Image.new(2, 1, fill: color).write(File.join(folder, "画面.png")) }

      output, status = run_cli("diff", *folders, "-o", File.join(directory, "差"), environment: { "LC_ALL" => "C" })
      expect([output.dup.force_encoding("UTF-8").lines.first, status]).to eq(["changed  画面.png  2 differing pixels in 0,0,2,1\n", 0])
    end
  end

  describe "animations" do
    def animation(changed: nil, count: 4, delay: 1 / 30.0)
      frames = Array.new(count) { |index| Tessel::Image.new(30, 20, fill: "#336699").fill_rect(index * 4, 4, 4, 4, "#ff0000") }
      frames[changed].fill_rect(20, 10, 5, 5, "#00ff00") if changed
      Flipbook::Animation.new(frames: frames, delays: [delay] * count, loop: true)
    end

    before { require "flipbook" }

    it "compares every frame, their number, and their speed" do
      expect(described_class.compare(animation, animation)).to have_attributes(match?: true, animation_change: nil, diff_pixels: 0)
      expect(described_class.compare(animation, animation(changed: 2))).to have_attributes(match?: false, animation_change: "frame 2 of 4", bounding_box: [20, 10, 5, 5])
      expect(described_class.compare(animation, animation(changed: 2), max_diff_pixels: 25)).to have_attributes(match?: true, diff_pixels: 25)
      expect(described_class.compare(animation, animation(count: 3))).to have_attributes(match?: false, animation_change: "expected 4 frames, actual 3")
      expect(described_class.compare(animation(delay: 0.1), animation(delay: 0.2))).to have_attributes(match?: false, animation_change: "frame 0 lasts 0.2 s, not 0.1")
      expect(described_class.compare(animation.frames.first, animation)).to have_attributes(match?: false, animation_change: "expected 1 frames, actual 4")
    end

    it "keeps them as snapshots, whose durations a file rounds" do
      with_snapshots do |config|
        expect { described_class.assert_snapshot(animation, "spinner") }.to raise_error(Lookalike::Pending)
        expect(described_class.assert_snapshot(animation, "spinner")).to be_match
        expect { described_class.assert_snapshot(animation(changed: 2), "spinner") }.to raise_error(Lookalike::Mismatch, /animation   : frame 2 of 4/)
        expect(Lookalike::Report.new(config.output_dir).to_markdown).to include("in 20,10,5,5, frame 2 of 4")
      end
      with_snapshots(ci: "true") do
        expect { described_class.assert_snapshot(animation, "spinner") }.to raise_error(Lookalike::Mismatch, /Snapshot missing/)
      end
    end

    it "compares GIF and APNG files and folders from the command line" do
      Dir.mktmpdir do |directory|
        %w[before after].each { |name| Dir.mkdir(File.join(directory, name)) }
        animation.write(File.join(directory, "a.gif"))
        animation(changed: 1).write(File.join(directory, "b.gif"))
        animation.write(File.join(directory, "before/spinner.png"))
        animation(changed: 1).write(File.join(directory, "after/spinner.png"))
        animation.write(File.join(directory, "before/gone.png"))
        output, status = run_cli("diff", File.join(directory, "a.gif"), File.join(directory, "b.gif"), "--exit-code")
        expect([output, status]).to eq(["25 differing pixels in 20,10,5,5 (frame 1 of 4)\n", 1])
        output, status = run_cli("diff", File.join(directory, "before"), File.join(directory, "after"))
        expect(status).to eq(0)
        expect(output).to include("missing  gone.png", "spinner.png  25 differing pixels in 20,10,5,5 (frame 1 of 4)", "2 of 2 images differ")
      end
    end

    it "asks for Flipbook, and names a broken file" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "a.gif")
        File.binwrite(path, "GIF89a")
        expect { described_class.compare(path, path) }.to raise_error(Tessel::DecodeError, /\A#{path}: (?!.*a\.gif)/)
        allow(Lookalike::Input).to receive(:require).with("flipbook").and_raise(LoadError)
        expect { described_class.compare(path, path) }.to raise_error(ArgumentError, /a\.gif: animations need the flipbook gem/)
      end
    end
  end

  def run_cli(*arguments, environment: {})
    root = File.expand_path("..", __dir__)
    output, status = Open3.capture2e(environment, RbConfig.ruby, "-I#{File.join(root, "lib")}", File.join(root, "exe", "lookalike"), *arguments)
    [output, status.exitstatus]
  end

  def with_snapshots(update: nil, ci: nil)
    Dir.mktmpdir do |directory|
      previous = Lookalike.config
      environment = ENV.to_h.slice("CI", "LOOKALIKE_UPDATE")
      config = Lookalike::Config.new
      config.snapshot_dir = File.join(directory, "snapshots")
      config.output_dir = File.join(directory, "output")
      Lookalike.instance_variable_set(:@config, config)
      ENV.update("CI" => ci, "LOOKALIKE_UPDATE" => update)
      yield config
    ensure
      Lookalike.instance_variable_set(:@config, previous)
      ENV.update({ "CI" => nil, "LOOKALIKE_UPDATE" => nil }.merge(environment))
    end
  end
end
