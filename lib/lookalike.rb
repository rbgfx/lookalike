# frozen_string_literal: true

require "json"
require "erb"
require "digest"
require "fileutils"
require "shellwords"
require "tessel"

require_relative "lookalike/version"

module Lookalike
  class Error < StandardError; end
  class Mismatch < Error
    attr_reader :name, :result, :expected_path, :actual_path, :diff_path

    def initialize(name, result:, expected_path: nil, actual_path: nil, diff_path: nil, missing: false)
      @name = name
      @result = result
      @expected_path = expected_path
      @actual_path = actual_path
      @diff_path = diff_path
      @missing = missing
      super(format_message)
    end

    def format_message
      return "Snapshot missing: #{@name}\n  expected    : #{@expected_path}\n  actual      : #{@actual_path}#{approval}" if @missing

      "Snapshot mismatch: #{@name}\n" \
        "#{"  size        : #{@result.size_change}\n" if @result.size_change}" \
        "#{"  animation   : #{@result.animation_change}\n" if @result.animation_change}" \
        "  diff pixels : #{@result.diff_pixels}\n" \
        "  diff ratio  : #{format("%.5f", @result.diff_ratio.ceil(5))}\n" \
        "  max delta   : #{@result.max_delta}\n" \
        "  diff bbox   : #{@result.bounding_box.inspect}\n" \
        "  expected    : #{@expected_path}\n" \
        "  actual      : #{@actual_path}\n" \
        "  diff        : #{@diff_path}#{approval}"
    end

    private

    # The file name holds the variant, which the snapshot name leaves out.
    def approval
      return unless @actual_path

      defaults = Config.new
      snapshot_dir = Lookalike.config.snapshot_dir.to_s
      output_dir = Lookalike.config.output_dir.to_s.chomp("/")
      command = ["lookalike", "approve", @actual_path.delete_prefix("#{output_dir}/").delete_suffix(".actual.png")]
      command.push("--snapshots", snapshot_dir) unless snapshot_dir == defaults.snapshot_dir
      command.push("--output", output_dir) unless output_dir == defaults.output_dir
      "\n  to approve  : #{command.shelljoin}"
    end
  end
  class Pending < Error; end

  class Result
    # For animations, the images are those of the first frame that differs, and animation_change says which one
    # it is, or how the number or the duration of the frames changed.
    attr_reader :expected, :actual, :diff_pixels, :max_delta, :bounding_box, :diff_image, :mode, :animation_change

    def initialize(expected:, actual:, diff_pixels:, max_delta:, bounding_box:, diff_image:, mode:, matched:, animation_change: nil)
      @expected = expected
      @actual = actual
      @diff_pixels = diff_pixels
      @max_delta = max_delta
      @bounding_box = bounding_box
      @diff_image = diff_image
      @mode = mode
      @matched = matched
      @animation_change = animation_change
    end

    # The same result for a frame of an animation.
    def in_animation(change, matched: match?)
      Result.new(expected: expected, actual: actual, diff_pixels: diff_pixels, max_delta: max_delta, bounding_box: bounding_box,
                 diff_image: diff_image, mode: mode, matched: matched, animation_change: change)
    end

    def match?
      @matched
    end

    # The share of differing pixels, from 0.0 to 1.0. Images of different sizes count the area that holds both.
    def diff_ratio
      total = [expected.width, actual.width].max * [expected.height, actual.height].max
      total.zero? ? 0.0 : diff_pixels.fdiv(total)
    end

    # Describes the sizes when they differ.
    def size_change
      sizes = [expected, actual].map { |image| "#{image.width}x#{image.height}" }
      "expected #{sizes[0]}, actual #{sizes[1]}" unless sizes.uniq.one?
    end

    def to_h
      { "match" => match?, "diff_pixels" => diff_pixels, "diff_ratio" => diff_ratio, "max_delta" => max_delta,
        "bounding_box" => bounding_box, "mode" => mode.to_s, **(animation_change ? { "animation_change" => animation_change } : {}) }
    end
  end

  class Config
    attr_accessor :snapshot_dir, :output_dir, :default_mode, :threshold, :max_diff_pixels, :max_diff_ratio
    attr_reader :variants

    def initialize
      @snapshot_dir = "test/snapshots"
      @output_dir = "tmp/lookalike"
      @default_mode = :perceptual
      @threshold = 0.1
      @max_diff_pixels = 0
      @max_diff_ratio = 0
      @variants = {}
    end

    def variant(name, **options)
      @variants[name.to_sym] = options
    end

    def options_for(name)
      @variants[name.to_sym] || {}
    end
  end

  module Input
    module_function

    # Returns an image, or an animation with frames and delays.
    def normalize(value)
      return value if value.is_a?(Tessel::Image) || animation?(value)
      if value.respond_to?(:width) && value.respond_to?(:height) && value.respond_to?(:to_rgba_bytes)
        return Tessel::Image.from_rgba(value.width, value.height, value.to_rgba_bytes)
      end
      return read(value) if value.respond_to?(:to_path) || value.is_a?(String)

      return normalize(value.to_image) if value.respond_to?(:to_image)

      raise TypeError, "unsupported image input: #{value.class}"
    end

    def animation?(value) = value.respond_to?(:frames) && value.respond_to?(:delays)
    def still(value) = animation?(value) ? value.frames.first : value

    # Most compared images did not change, and their files need no second decoding.
    def same_file?(expected, actual)
      [expected, actual].all? { |value| (value.is_a?(String) || value.respond_to?(:to_path)) && File.file?(value) } && FileUtils.compare_file(expected, actual)
    end

    # Phones store many photos sideways, so they are compared as viewers show them.
    def read(path)
      return read_animation(path) if animated_file?(path)

      image = Tessel.read(path)
      image.respond_to?(:upright) ? image.upright : image
    rescue Tessel::DecodeError, Tessel::UnsupportedError, Tessel::LimitError => e
      raise e.class, "#{path}: #{e.message}"
    end

    # The control chunk of an animated PNG file comes before the image, which is the first frame only.
    def animated_file?(path)
      return false unless File.file?(path)

      bytes = File.binread(path)
      bytes.start_with?("GIF8") || (bytes.start_with?(Tessel::SIGNATURE) && bytes[/acTL|IDAT/n] == "acTL")
    end

    def read_animation(path)
      begin
        require "flipbook"
      rescue LoadError
        raise ArgumentError, "#{path}: animations need the flipbook gem; run `gem install flipbook`"
      end
      begin
        # Flipbook reads less by default, because it also reads files of strangers.
        Flipbook.read_animation(path, max_total_pixels: 500_000_000)
      rescue Flipbook::Error => e
        raise Tessel::DecodeError, e.message
      end
    end
  end

  module Metrics
    module Channel
      module_function

      # Yields the position and expected color of each pixel that counts as different.
      def compare(expected, actual, max_delta:, allowed_pixels:)
        diff = 0
        maximum = 0
        left_x = right_x = top = bottom = nil
        each_difference(expected, actual) do |x, y, left, right|
          delta = [
            ((left >> 24) - (right >> 24)).abs, (((left >> 16) & 255) - ((right >> 16) & 255)).abs,
            (((left >> 8) & 255) - ((right >> 8) & 255)).abs, ((left & 255) - (right & 255)).abs
          ].max
          next unless delta > max_delta

          diff += 1
          maximum = delta if delta > maximum
          # Rows come from top to bottom.
          top ||= y
          bottom = y
          left_x = x if left_x.nil? || x < left_x
          right_x = x if right_x.nil? || x > right_x
          yield x, y, left, false if block_given?
        end
        [diff <= allowed_pixels, diff, maximum, top && [left_x, top, right_x - left_x + 1, bottom - top + 1]]
      end

      # Equal pixels never count as different in any mode, so they are skipped.
      # Colors are 0xRRGGBBAA integers.
      def each_difference(expected, actual)
        row_bytes = expected.width * 4
        expected_bytes = expected.bytes
        actual_bytes = actual.bytes
        expected.height.times do |y|
          expected_row = expected_bytes.byteslice(y * row_bytes, row_bytes)
          actual_row = actual_bytes.byteslice(y * row_bytes, row_bytes)
          next if expected_row == actual_row

          actual_pixels = actual_row.unpack("N*")
          expected_row.unpack("N*").each_with_index do |left, x|
            right = actual_pixels[x]
            yield x, y, left, right unless left == right
          end
        end
      end
    end

    module YIQ
      UNITS = Array.new(256) { |channel| channel / 255.0 }.freeze
      private_constant :UNITS

      module_function

      # Yields like Channel.compare, with true for a pixel ignored as antialiasing.
      def compare(expected, actual, threshold:, allowed_pixels:, ignore_antialiasing: false)
        diff = 0
        maximum = 0
        left_x = right_x = top = bottom = nil
        last_left = last_right = delta = nil
        edges = Antialiasing::Detector.new(expected, actual) if ignore_antialiasing
        Channel.each_difference(expected, actual) do |x, y, left, right|
          # Neighbors often change between the same two colors.
          unless left == last_left && right == last_right
            last_left = left
            last_right = right
            delta = distance(left, right)
            rounded = (delta * 255).round
            maximum = rounded if rounded > maximum
          end
          next unless delta > threshold

          antialias = ignore_antialiasing && edges.antialiased?(x, y)
          yield x, y, left, antialias if block_given?
          next if antialias

          diff += 1
          # Rows come from top to bottom.
          top ||= y
          bottom = y
          left_x = x if left_x.nil? || x < left_x
          right_x = x if right_x.nil? || x > right_x
        end
        [diff <= allowed_pixels, diff, maximum, top && [left_x, top, right_x - left_x + 1, bottom - top + 1]]
      end

      def distance(left, right)
        if left & right & 255 == 255
          red = UNITS[left >> 24] - UNITS[right >> 24]
          green = UNITS[(left >> 16) & 255] - UNITS[(right >> 16) & 255]
          blue = UNITS[(left >> 8) & 255] - UNITS[(right >> 8) & 255]
        else
          red, green, blue = composite(left).zip(composite(right)).map { |first, second| first - second }
        end
        luma = 0.29889531 * red + 0.58662247 * green + 0.11448223 * blue
        in_phase = 0.59597799 * red - 0.27417610 * green - 0.32180189 * blue
        quadrature = 0.21147017 * red - 0.52261711 * green + 0.31114694 * blue
        Math.sqrt(0.5053 * (luma * luma) + 0.299 * (in_phase * in_phase) + 0.1957 * (quadrature * quadrature))
      end

      # Places the color on white and scales it to 0..1.
      def composite(pixel)
        red = pixel >> 24
        green = (pixel >> 16) & 255
        blue = (pixel >> 8) & 255
        return [UNITS[red], UNITS[green], UNITS[blue]] if pixel & 255 == 255

        alpha = (pixel & 255) / 255.0
        white = 255 * (1 - alpha)
        [(red * alpha + white) / 255.0, (green * alpha + white) / 255.0, (blue * alpha + white) / 255.0]
      end
    end

    module_function

    def compare(expected, actual, mode:, max_delta:, threshold:, allowed_pixels:, ignore_antialiasing:, &block)
      return Channel.compare(expected, actual, max_delta: max_delta, allowed_pixels: allowed_pixels, &block) if mode == :channel

      YIQ.compare(expected, actual, threshold: threshold, allowed_pixels: allowed_pixels, ignore_antialiasing: ignore_antialiasing, &block)
    end
  end

  module Antialiasing
    # Keeps the brightness of each row it reads, because neighbors share pixels.
    class Detector
      def initialize(expected, actual)
        luminances = Hash.new { |cache, pixel| cache[pixel] = luminance(pixel) }
        @rows = [expected, actual].map do |image|
          bytes = image.bytes
          row_bytes = image.width * 4
          Hash.new do |rows, y|
            rows[y] = y.between?(0, image.height - 1) ? bytes.byteslice(y * row_bytes, row_bytes).unpack("N*").map { |pixel| luminances[pixel] } : []
          end
        end
      end

      def antialiased?(x, y)
        first = [x - 1, 0].max
        between = false
        @rows.each do |rows|
          low, high = (rows[y - 1][first..x + 1] || []).concat(rows[y][first..x + 1], rows[y + 1][first..x + 1] || []).minmax
          return false unless high - low > 0.1

          center = rows[y][x]
          between ||= center > low + 0.02 && center < high - 0.02
        end
        between
      end

      private

      def luminance(pixel)
        red, green, blue = Metrics::YIQ.composite(pixel)
        0.29889531 * red + 0.58662247 * green + 0.11448223 * blue
      end
    end

    module_function

    def detect?(image, x, y, other)
      Detector.new(image, other).antialiased?(x, y)
    end
  end

  module DiffRenderer
    # A third of each byte value, with the hyphen escaped for String#tr.
    THIRDS = Array.new(256) { |channel| channel / 3 }.pack("C*").gsub("-", "\\-").freeze
    private_constant :THIRDS

    module_function

    def render(expected, actual, mode: :channel, threshold: 0.1, max_delta: 0, ignore_antialiasing: false)
      measure(expected, actual, mode: mode, threshold: threshold, max_delta: max_delta, allowed_pixels: 0, ignore_antialiasing: ignore_antialiasing).first
    end

    # Returns the diff image followed by the values of Metrics.compare.
    def measure(expected, actual, **options)
      row_bytes = expected.width * 4
      bytes = darken(expected.bytes)
      row = row_y = nil
      # Rows come from top to bottom, and only those with a difference are read pixel by pixel.
      write = -> { bytes[row_y * row_bytes, row_bytes] = row.pack("N*") if row }
      metrics = Metrics.compare(expected, actual, **options) do |x, y, color, antialias|
        unless y == row_y
          write.call
          row_y = y
          row = bytes.byteslice(y * row_bytes, row_bytes).unpack("N*")
        end
        row[x] = antialias ? 0xffdc00ff : 0xff0000ff | (((color >> 16) & 255) / 2 << 16)
      end
      write.call
      [ImageBuilder.from_rgba(expected.width, expected.height, bytes), *metrics]
    end

    # An opaque image with a third of the brightness. One large Integer sets the alpha of all pixels at once.
    # Marshal stores it as its bytes, and the type "l" lets it load nothing but an Integer.
    def darken(bytes)
      size = bytes.bytesize
      thirds, opaque = [bytes.tr("\0-\xFF".b, THIRDS), "\0\0\0\xFF".b * (size / 4)].map { |part| Marshal.load("\x04\bl+\x04".b << [size / 2].pack("V") << part) }
      Marshal.dump(thirds | opaque).byteslice(-size, size)
    end

    class ImageBuilder < Tessel::Image; end
  end

  module_function

  def config
    @config ||= Config.new
  end

  def configure
    yield config
  end

  def compare(expected, actual, mode: config.default_mode, max_delta: 0, allowed_pixels: config.max_diff_pixels, max_diff_pixels: nil, max_diff_ratio: config.max_diff_ratio, threshold: config.threshold, ignore_antialiasing: false, ignore_regions: [])
    mode = mode.to_sym
    raise ArgumentError, "unknown comparison mode: #{mode}; use channel or perceptual" unless %i[channel perceptual].include?(mode)
    allowed_pixels = max_diff_pixels unless max_diff_pixels.nil?
    allowed_pixels = Integer(allowed_pixels)
    raise ArgumentError, "allowed pixels must not be negative" if allowed_pixels.negative?
    max_diff_ratio = Float(max_diff_ratio)
    raise ArgumentError, "max diff ratio must be between 0 and 1" unless (0..1).cover?(max_diff_ratio)
    max_delta = Integer(max_delta)
    raise ArgumentError, "max delta must be between 0 and 255" unless max_delta.between?(0, 255)
    threshold = Float(threshold)
    raise ArgumentError, "threshold must be finite and non-negative" unless threshold.finite? && !threshold.negative?
    same = Input.same_file?(expected, actual)
    expected = Input.normalize(expected)
    original = same ? expected.dup : Input.normalize(actual)
    if [expected, original].any? { |input| Input.animation?(input) }
      return compare_animations(expected, original, mode: mode, max_delta: max_delta, allowed_pixels: allowed_pixels, max_diff_ratio: max_diff_ratio, threshold: threshold, ignore_antialiasing: ignore_antialiasing, ignore_regions: ignore_regions)
    end

    # Rounding first keeps 0.29 of 100 pixels at 29 despite the float error.
    allowed_pixels = [allowed_pixels, (max_diff_ratio * expected.width * expected.height).round(6).floor].max
    options = { mode: mode, max_delta: max_delta, threshold: threshold, allowed_pixels: allowed_pixels, ignore_antialiasing: ignore_antialiasing }
    actual = hide_regions(expected, original, ignore_regions)
    unless expected.width == actual.width && expected.height == actual.height
      width = [expected.width, actual.width].max
      height = [expected.height, actual.height].max
      padded_expected = Tessel::Image.new(width, height)
      padded_actual = Tessel::Image.new(width, height)
      padded_expected.blit(expected, 0, 0, blend: :copy)
      padded_actual.blit(actual, 0, 0, blend: :copy)
      overlap_width = [expected.width, actual.width].min
      overlap_height = [expected.height, actual.height].min
      shared_expected = expected.crop(0, 0, overlap_width, overlap_height)
      shared_actual = actual.crop(0, 0, overlap_width, overlap_height)
      _matched, diff, maximum, box = Metrics.compare(shared_expected, shared_actual, **options)
      diff_image = DiffRenderer.measure(padded_expected, padded_actual, **options).first
      # The pixels outside the shared area form a strip at the right, at the bottom, or both.
      diff_image.fill_rect(overlap_width, 0, width - overlap_width, height, [255, 0, 0, 255])
      diff_image.fill_rect(0, overlap_height, width, height - overlap_height, [255, 0, 0, 255])
      left = overlap_height < height ? 0 : overlap_width
      top = overlap_width < width ? 0 : overlap_height
      dimension_box = [left, top, width - left, height - top]
      dimension_diff = width * height - overlap_width * overlap_height
      if dimension_diff.positive?
        diff += dimension_diff
        maximum = [maximum, 255].max
        if box
          x0 = [box[0], dimension_box[0]].min
          y0 = [box[1], dimension_box[1]].min
          x1 = [box[0] + box[2] - 1, dimension_box[0] + dimension_box[2] - 1].max
          y1 = [box[1] + box[3] - 1, dimension_box[1] + dimension_box[3] - 1].max
          box = [x0, y0, x1 - x0 + 1, y1 - y0 + 1]
        else
          box = dimension_box
        end
      end
      return Result.new(expected: expected, actual: original, diff_pixels: diff, max_delta: maximum, bounding_box: box, diff_image: diff_image, mode: mode, matched: false)
    end
    return Result.new(expected: expected, actual: original, diff_pixels: 0, max_delta: 0, bounding_box: nil, diff_image: nil, mode: mode, matched: true) if expected.bytes == actual.bytes

    diff_image, matched, diff, maximum, box = DiffRenderer.measure(expected, actual, **options)
    Result.new(expected: expected, actual: original, diff_pixels: diff, max_delta: maximum, bounding_box: box, diff_image: diff_image, mode: mode, matched: matched)
  end

  # Compares each frame with the one at the same place, up to the first that does not match. The limits apply to each frame.
  def compare_animations(expected, actual, **options)
    frames, delays = [expected, actual].map { |input| Input.animation?(input) ? [input.frames, input.delays] : [[input], [nil]] }.transpose
    counts = frames.map(&:length)
    worst = nil
    counts.min.times do |index|
      result = compare(frames[0][index], frames[1][index], **options)
      return result.in_animation("frame #{index} of #{counts[0]}") unless result.match?

      worst = result if worst.nil? || result.diff_pixels > worst.diff_pixels
    end
    return worst.in_animation("expected #{counts[0]} frames, actual #{counts[1]}", matched: false) unless counts.uniq.one?

    # Files round the durations, so less than a millisecond does not count.
    index = delays[0].zip(delays[1]).find_index { |before, after| (before - after).abs >= 0.001 } if counts[0] > 1
    return worst unless index

    seconds = delays.map { |list| list[index].to_f.round(3) }
    worst.in_animation("frame #{index} lasts #{seconds[1]} s, not #{seconds[0]}", matched: false)
  end
  private_class_method :compare_animations

  # Copies the expected pixels over the ignored regions, so nothing differs there.
  def hide_regions(expected, actual, regions)
    return actual if regions.empty?

    regions.each_with_object(actual.dup) do |region, hidden|
      x, y, width, height = region
      raise ArgumentError, "ignored regions must be [x, y, width, height]" unless region.is_a?(Array) && region.length == 4 && region.all?(Integer) && width.positive? && height.positive?

      hidden.blit(expected, x, y, sx: x, sy: y, w: width, h: height, blend: :copy)
    end
  end
  private_class_method :hide_regions

  def assert_snapshot(actual, name, **options)
    actual = Input.normalize(actual)
    variant = options.delete(:variant)
    variant_options = config.options_for(variant || :default)
    options = variant_options.merge(options)
    store = Store.new(config)
    expected_path = store.path(name, variant: variant)
    actual_path = store.output_path(name, "actual", variant: variant)
    diff_path = store.output_path(name, "diff", variant: variant)
    expected_copy = store.output_path(name, "expected", variant: variant)
    FileUtils.mkdir_p(File.dirname(actual_path))
    FileUtils.rm_f([expected_copy, diff_path])
    actual.write(actual_path)
    unless File.file?(expected_path)
      if update?(name)
        FileUtils.mkdir_p(File.dirname(expected_path))
        actual.write(expected_path)
        result = compare(actual, actual, **options)
        record_result(name, result, status: "updated", variant: variant, expected_path: expected_path, actual_path: actual_path)
        return result
      end
      if ["", "false"].include?(ENV["CI"].to_s)
        FileUtils.mkdir_p(File.dirname(expected_path))
        actual.write(expected_path)
        record_result(name, compare(actual, actual, **options), status: "pending", variant: variant, expected_path: expected_path, actual_path: actual_path)
        raise Pending, "created new snapshot: #{expected_path}"
      end

      still = Input.still(actual)
      result = compare(still, Tessel::Image.new(still.width, still.height))
      record_result(name, result, status: "failed", variant: variant, expected_path: expected_path, actual_path: actual_path)
      raise Mismatch.new(name, result: result, expected_path: expected_path, actual_path: actual_path, missing: true)
    end

    result = compare(expected_path, actual, **options)
    FileUtils.cp(expected_path, expected_copy)
    if result.match?
      record_result(name, result, status: "passed", variant: variant, expected_path: expected_path, actual_path: actual_path)
      return result
    end
    result.diff_image&.write(diff_path)
    if update?(name)
      expected_path = store.path(name, variant: variant, fallback: false)
      actual.write(expected_path)
      record_result(name, result, status: "updated", variant: variant, expected_path: expected_path, actual_path: actual_path, diff_path: diff_path)
      return compare(actual, actual, **options)
    end
    record_result(name, result, status: "failed", variant: variant, expected_path: expected_path, actual_path: actual_path, diff_path: diff_path)
    raise Mismatch.new(name, result: result, expected_path: expected_path, actual_path: actual_path, diff_path: diff_path)
  end

  def record_result(name, result, **details)
    Report.new.record(name, result, **details)
  end
  private_class_method :record_result

  def update?(name)
    value = ENV["LOOKALIKE_UPDATE"]
    return false unless value
    return true if value == "1" || value == "true"

    value.split(",").any? { |pattern| File.fnmatch?(pattern, name.to_s) }
  end
  private_class_method :update?

  class Store
    def initialize(config = Lookalike.config)
      @config = config
    end

    # A variant without a snapshot of its own falls back to the shared snapshot.
    def path(name, variant: nil, fallback: true)
      relative = safe_name(name)
      candidate = variant ? File.join(@config.snapshot_dir, "#{relative}@#{safe_variant(variant)}.png") : nil
      candidate && (!fallback || File.file?(candidate)) ? candidate : File.join(@config.snapshot_dir, "#{relative}.png")
    end

    def output_path(name, suffix, variant: nil)
      raise ArgumentError, "invalid output suffix" unless %w[actual expected diff].include?(suffix)
      File.join(@config.output_dir, "#{safe_name(name)}#{variant ? "@#{safe_variant(variant)}" : ""}.#{suffix}.png")
    end

    private

    def safe_name(name)
      name = String(name)
      raise ArgumentError, "snapshot name must be relative" if name.empty? || name.start_with?("/", "\\") || name.include?("\\") || name.include?("\0") || name.split("/").include?("..") || name.match?(/\A[A-Za-z]:/)

      name
    end

    def safe_variant(variant)
      value = variant.to_s
      raise ArgumentError, "invalid snapshot variant" unless value.match?(/\A[a-zA-Z0-9_-]+\z/)
      value
    end
  end

  module Assertions
    def assert_snapshot(actual, name = nil, **options)
      result = Lookalike.assert_snapshot(actual, name || default_snapshot_name, **options)
      assert(true) if respond_to?(:assert)
      result
    rescue Pending => e
      if respond_to?(:pend)
        pend(e.message)
      elsif respond_to?(:skip)
        skip(e.message)
      else
        raise
      end
    rescue Mismatch => e
      respond_to?(:flunk) ? flunk(e.message) : raise
    end

    private

    # The description of an RSpec example, or the class and method of another test. More snapshots of one test are numbered.
    def default_snapshot_name
      example = ::RSpec.current_example if defined?(::RSpec::Core)
      parts = example ? [example.full_description] : [self.class.name, respond_to?(:method_name) ? method_name : name]
      base = parts.map { |part| part.to_s.gsub(/[^\p{Alnum}_]+/, "-").gsub(/\A-|-\z/, "") }.join("/")
      raise ArgumentError, "the name of this test is too long for a file, so pass a snapshot name" if base.bytesize > 200

      count = @unnamed_snapshots = (@unnamed_snapshots || 0) + 1
      count == 1 ? base : "#{base}-#{count}"
    end
  end

  module TestUnit
    def assert_snapshot(actual, name = nil, **options)
      super
    rescue Pending => e
      pend(e.message)
    rescue Mismatch => e
      flunk(e.message)
    end
  end

  module Minitest
    def assert_snapshot(actual, name = nil, **options)
      super
    rescue Pending => e
      skip(e.message)
    rescue Mismatch => e
      flunk(e.message)
    end
  end

  # Compares the PNG files of two folders by their relative paths.
  class Folders
    # The status is :same, :changed, :missing from the actual folder, :new in it, or :broken for a file
    # that cannot be read. Only a broken entry has an error.
    # An entry keeps no pixels, so a run may hold any number of images.
    Entry = Struct.new(:name, :status, :diff_pixels, :size_change, :bounding_box, :error, :animation_change)

    def initialize(expected, actual)
      @expected = expected.to_s.chomp("/")
      @actual = actual.to_s.chomp("/")
    end

    # With output, writes a report there about each image that is not the same.
    # With jobs, that many processes share the images.
    def compare(output: nil, jobs: 1, **options)
      raise ArgumentError, "jobs must be a positive integer" unless jobs.is_a?(Integer) && jobs.positive?

      output = output.to_s.chomp("/") if output
      names = [@expected, @actual].flat_map { |folder| names_in(folder, output) }.uniq.sort
      raise ArgumentError, "no PNG files in #{@expected} or #{@actual}" if names.empty?

      # Stands for every pair of equal files, and reports wrong options even when all files are equal.
      blank = Tessel::Image.new(1, 1)
      same = Lookalike.compare(blank, blank, **options)
      entries = share(names, jobs) do |name|
        status, result = compare_files(name, same.mode, options) || [:same, same]
        save(name, status, result, output) if output
        Entry.new(name, status, result.diff_pixels, result.size_change, result.bounding_box, nil, result.animation_change)
      rescue Tessel::DecodeError, Tessel::UnsupportedError, Tessel::LimitError => e
        save(name, :broken, { "error" => e.message }, output) if output
        Entry.new(name, :broken, nil, nil, nil, e.message)
      end
      Report.new(output).write(entries.reject { |entry| %i[same broken].include?(entry.status) }.map { |entry| File.join(output, "#{entry.name}.actual.png") }) if output
      entries
    end

    private

    # Yields each name and returns the entries in order.
    def share(names, jobs)
      jobs = [jobs, names.length].min
      return names.map { |name| yield name } if jobs == 1 || !Process.respond_to?(:fork)

      # Neighbors go to different processes, because changed images are often in one folder.
      workers = names.group_by.with_index { |_, index| index % jobs }.values.map do |part|
        reader, writer = IO.pipe(binmode: true)
        pid = Process.fork do
          reader.close
          writer << Marshal.dump(part.map { |name| yield name })
          writer.close
          exit!(0)
        ensure
          exit!(1)
        end
        writer.close
        [part, reader, Process.detach(pid)]
      end
      entries = workers.flat_map do |part, reader, process|
        bytes = reader.read
        # The images of a failed process are compared here, which also raises its error.
        process.value.success? ? Marshal.load(bytes) : part.map { |name| yield name }
      end
      entries.sort_by(&:name)
    ensure
      # After an error, the other processes would go on writing to the report.
      workers&.each do |_, reader, process|
        reader.close
        Process.kill(:KILL, process.pid) if process.alive?
      rescue Errno::ESRCH
        nil
      end
    end

    def names_in(folder, output)
      raise ArgumentError, "not a folder: #{folder}" unless File.directory?(folder)

      # The images of an earlier report do not count when the report is inside a compared folder.
      report = "#{File.expand_path(output)}/" if output
      raise ArgumentError, "the output must not be a folder that holds #{folder}" if report && "#{File.expand_path(folder)}/".start_with?(report)

      files = Dir.glob("**/*.png", base: folder).reject { |file| report && File.expand_path(file, folder).start_with?(report) }
      files.map { |file| file.delete_suffix(".png") }
    end

    # Returns nil for equal files, which most images of a run are. They need no decoding.
    def compare_files(name, mode, options)
      expected, actual = paths(name)
      return [:missing, unmatched(expected, mode)] unless File.file?(actual)
      return [:new, unmatched(actual, mode)] unless File.file?(expected)
      return if File.size(expected) == File.size(actual) && File.binread(expected) == File.binread(actual)

      result = Lookalike.compare(expected, actual, **options)
      [result.match? ? :same : :changed, result]
    end

    def paths(name)
      [@expected, @actual].map { |folder| File.join(folder, "#{name}.png") }
    end

    # An image without a counterpart differs in every pixel.
    def unmatched(path, mode)
      image = Input.still(Input.read(path))
      Result.new(expected: image, actual: image, diff_pixels: image.width * image.height, max_delta: 255,
                 bounding_box: [0, 0, image.width, image.height], diff_image: nil, mode: mode, matched: false)
    end

    # Uses the file names of failed snapshots, so that "lookalike approve" accepts the new images.
    def save(name, status, result, output)
      expected, actual = paths(name)
      expected_copy, actual_copy, diff = %w[expected actual diff].map { |kind| File.join(output, "#{name}.#{kind}.png") }
      FileUtils.mkdir_p(File.dirname(diff))
      FileUtils.rm_f([expected_copy, actual_copy, diff])
      # A broken image is not copied, so that "lookalike approve" cannot accept it.
      unless %i[same broken].include?(status)
        FileUtils.cp(expected, expected_copy) unless status == :new
        FileUtils.cp(actual, actual_copy) unless status == :missing
      end
      result.diff_image.write(diff) if status == :changed
      Report.new(output).record(name, result, status: { same: "passed", broken: "broken" }.fetch(status, "failed"), expected_path: expected, actual_path: actual,
                                              diff_path: (diff if status == :changed))
    end
  end

  class Report
    def initialize(output_dir = Lookalike.config.output_dir)
      @output_dir = output_dir.to_s.chomp("/")
    end

    def record(name, result, status:, variant: nil, expected_path:, actual_path:, diff_path: nil)
      relative = Digest::SHA256.hexdigest(JSON.generate([Store.new.send(:safe_name, name), variant&.to_s]))
      path = File.join(@output_dir, "results", "#{relative}.json")
      FileUtils.mkdir_p(File.dirname(path))
      payload = result.to_h.merge("name" => name.to_s, "variant" => variant&.to_s, "status" => status,
                                 "expected" => expected_path, "actual" => actual_path, "diff" => diff_path)
      File.write(path, JSON.generate(payload))
    end

    # The path of each actual image, also when only the expected image exists.
    def entries
      Dir.glob("**/*.{actual,expected}.png", base: @output_dir).map { |path| File.join(@output_dir, path.sub(/\.expected\.png\z/, ".actual.png")) }.uniq.sort
    end

    def results
      Dir.glob("results/*.json", base: @output_dir).sort.filter_map do |file|
        JSON.parse(File.read(File.join(@output_dir, file)))
      rescue JSON::ParserError
        nil
      end
    end

    # The snapshots that no recorded test compared. A snapshot of another variant belongs to a test that ran.
    def unused(snapshot_dir = Lookalike.config.snapshot_dir)
      names = results.map { |result| result["name"] }.uniq
      raise ArgumentError, "no results in #{@output_dir}, run the tests first" if names.empty?

      Dir.glob("**/*.png", base: snapshot_dir).sort.filter_map do |file|
        name = file.delete_suffix(".png")
        File.join(snapshot_dir, file) unless names.include?(name) || names.include?(name.sub(/@[a-zA-Z0-9_-]+\z/, ""))
      end
    end

    # Maps the full path of each actual image in this directory to its result.
    # Results hold the paths of the machine that ran the tests, so they are not used here.
    def results_by_image(results = self.results)
      results.to_h do |result|
        name = result["variant"] ? "#{result["name"]}@#{result["variant"]}" : result["name"]
        [File.expand_path("#{name}.actual.png", @output_dir), result]
      end
    end

    # A table of the snapshots that did not pass, for the summary of a CI job.
    def to_markdown
      results = self.results
      others = results.reject { |result| result["status"] == "passed" }.sort_by { |result| [result["status"], result["name"], result["variant"].to_s] }
      rows = others.map do |result|
        name = [result["name"], result["variant"]].compact.join("@")
        region = " in #{result["bounding_box"].join(",")}" if result["bounding_box"]
        region = "#{region}, #{result["animation_change"]}" if result["animation_change"]
        missing = %w[expected actual].find { |kind| !File.file?(File.join(@output_dir, "#{name}.#{kind}.png")) }
        difference = result["error"] || (missing && "no #{missing} image") || format("%d pixels (%.2f%%)%s", result["diff_pixels"], result["diff_ratio"] * 100, region)
        "| #{[name, result["status"], difference].map { |cell| cell.to_s.gsub(/[\\|<`]/) { |sign| "\\#{sign}" }.tr("\n", " ") }.join(" | ")} |"
      end
      counts = results.map { |result| result["status"] }.tally.sort.map { |name, count| "#{count} #{name}" }.join(", ")
      table = ["", "| Snapshot | Status | Difference |", "| --- | --- | --- |", *rows] if rows.any?
      ["### Snapshots: #{counts.empty? ? "no results" : counts}", *table].join("\n") << "\n"
    end

    # With embed, the page holds its images and leaves out snapshots that passed.
    def write(entries = self.entries, embed: false)
      path = File.join(@output_dir, "index.html")
      FileUtils.mkdir_p(@output_dir)
      results = self.results
      results_by_image = self.results_by_image(results)
      status = ->(actual) { results_by_image.dig(File.expand_path(actual), "status") }
      entries = entries.reject { |actual| status.call(actual) == "passed" } if embed
      failed, others = entries.partition { |actual| status.call(actual) == "failed" }
      body = (failed + others).map do |actual|
        result = results_by_image[File.expand_path(actual)]
        base = actual.delete_suffix(".actual.png")
        expected = "#{base}.expected.png"
        diff = "#{base}.diff.png"
        name = base.delete_prefix("#{@output_dir}/")
        sizes = [expected, actual].map { |file| File.binread(file, 8, 16).to_s.unpack("N2").map(&:to_i) if File.file?(file) }
        resized = " (expected #{sizes[0].join("x")}, actual #{sizes[1].join("x")})" if sizes.all? && sizes.uniq.length > 1
        summary = "<p>#{ERB::Util.html_escape("#{result["status"]}, #{result["diff_pixels"]} differing pixels#{" in #{result["bounding_box"].join(",")}" if result["bounding_box"]}#{resized}#{", #{result["animation_change"]}" if result["animation_change"]}")}</p>" if result
        source = ->(file) { embed ? "data:image/png;base64,#{[File.binread(file)].pack("m0")}" : ERB::Util.html_escape(file.delete_prefix("#{@output_dir}/")) }
        comparison = if !File.file?(actual)
          "<p>no actual image</p><img src='#{source.call(expected)}' alt='expected'>"
        elsif File.file?(expected)
          # The wider image fills the box and the other one keeps its share, so both shrink alike in a narrow window.
          widths = sizes.map { |size| [size[0].to_i, 1].max }
          shares = widths.map { |width| "width:#{(width * 100.0 / widths.max).round(4)}%" }
          "<label>actual <input type='range' min='0' max='100' value='50' aria-label='actual image coverage'> expected</label>" \
            "<div class='compare' style='width:#{widths.max}px'><img src='#{source.call(expected)}' alt='expected' style='#{shares[0]}'>" \
            "<img class='actual' src='#{source.call(actual)}' alt='actual' style='#{shares[1]}'></div>"
        else
          "<p>no expected image yet</p><img src='#{source.call(actual)}' alt='actual'>"
        end
        "<section><h2>#{ERB::Util.html_escape(name)}</h2>#{summary}#{comparison}" \
          "#{"<img src='#{source.call(diff)}' alt='difference'>" if File.file?(diff)}</section>"
      end.join
      broken = results.select { |result| result["status"] == "broken" }.sort_by { |result| result["name"] }.map do |result|
        "<section><h2>#{ERB::Util.html_escape(result["name"])}</h2><p>broken, #{ERB::Util.html_escape(result["error"])}</p></section>"
      end
      body = broken.join + body
      counts = results.map { |result| result["status"] }.tally.sort.map { |name, count| "#{count} #{name}" }.join(", ")
      body = "<p>Every snapshot passed.</p>" if body.empty? && !results.empty?
      body = "<h1>#{ERB::Util.html_escape(counts)}</h1>#{body}" unless counts.empty?
      File.write(path, "<!doctype html><meta charset='utf-8'><title>Lookalike</title>" \
        "<style>body{font:14px sans-serif;background:#171923;color:#eee}h1{font-size:1.2rem}label{display:block;margin-bottom:.5rem}label input{vertical-align:middle}section{margin:2rem 0}section img{max-width:100%}.compare{display:inline-grid;max-width:100%;align-items:start;margin-right:.5rem}.compare img{grid-area:1/1}.compare .actual{clip-path:inset(0 50% 0 0)}</style>" \
        "#{body}<script>document.querySelectorAll('section').forEach(s=>{const range=s.querySelector('input');if(range)range.oninput=()=>s.querySelector('.actual').style.clipPath=`inset(0 ${100-range.value}% 0 0)`;});</script>")
      File.write(File.join(@output_dir, "results.json"), JSON.generate(results))
      path
    end
  end
end
