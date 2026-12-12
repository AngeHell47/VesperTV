import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/linux_render_size.dart';

void main() {
  group('linuxDrawSize', () {
    test('a picture that fits the screen keeps its own size', () {
      expect(linuxDrawSize(1920, 1080, 2560, 1440), isNull);
      expect(linuxDrawSize(2560, 1440, 2560, 1440), isNull);
      expect(linuxDrawSize(1280, 720, 1280, 720), isNull);
    });

    test('4K on a smaller screen is drawn at the screen size (GitHub #30)', () {
      expect(linuxDrawSize(3840, 2160, 2560, 1440),
          (width: 2560, height: 1440));
      expect(
          linuxDrawSize(3840, 2160, 1280, 720), (width: 1280, height: 720));
      expect(linuxDrawSize(3840, 2160, 1920, 1080),
          (width: 1920, height: 1080));
    });

    test('keeps the picture shape inside the screen', () {
      // A 2.39:1 film: limited by the width.
      expect(linuxDrawSize(3840, 1608, 2560, 1440),
          (width: 2560, height: 1072));
      // DCI 4K on a 1080p screen.
      expect(linuxDrawSize(4096, 2160, 1920, 1080),
          (width: 1920, height: 1013));
      // A 16:10 screen: limited by the width, never past the screen.
      final s = linuxDrawSize(3840, 2160, 1920, 1200)!;
      expect(s, (width: 1920, height: 1080));
    });

    test('unknown sizes change nothing', () {
      expect(linuxDrawSize(0, 0, 2560, 1440), isNull);
      expect(linuxDrawSize(3840, 2160, 0, 0), isNull);
    });
  });

  group('LinuxRenderSizer', () {
    test('a 4K texture on a 1440p screen gets the screen size once', () {
      final sizer = LinuxRenderSizer();
      // media_kit's first 1x1 texture, then the stream's own 3840x2160.
      expect(sizer.onTexture(1, 1, 2560, 1440), isFalse);
      expect(sizer.onTexture(3840, 2160, 2560, 1440), isTrue);
      expect(sizer.fixed, (width: 2560, height: 1440));
      // The resized texture (and the same 4K stream again) ask nothing more.
      expect(sizer.onTexture(2560, 1440, 2560, 1440), isFalse);
      expect(sizer.onVideo(3840, 2160, 2560, 1440), isFalse);
    });

    test('Software video (at most 1920x1080) is left alone on 1080p+', () {
      final sizer = LinuxRenderSizer();
      expect(sizer.onTexture(1920, 1080, 2560, 1440), isFalse);
      expect(sizer.onTexture(1920, 1080, 1920, 1080), isFalse);
      expect(sizer.fixed, isNull);
      // No size set: a stream's own size never sets one by itself.
      expect(sizer.onVideo(3840, 2160, 2560, 1440), isFalse);
      expect(sizer.fixed, isNull);
    });

    test('an HD channel after a 4K one gets its own size back', () {
      final sizer = LinuxRenderSizer();
      expect(sizer.onTexture(3840, 2160, 2560, 1440), isTrue);
      expect(sizer.onVideo(1920, 1080, 2560, 1440), isTrue);
      expect(sizer.fixed, isNull);
      // The next 4K channel is caught by its texture again.
      expect(sizer.onTexture(1920, 1080, 2560, 1440), isFalse);
      expect(sizer.onTexture(3840, 2160, 2560, 1440), isTrue);
      expect(sizer.fixed, (width: 2560, height: 1440));
    });

    test('a 4K film of another shape follows its shape', () {
      final sizer = LinuxRenderSizer();
      expect(sizer.onTexture(3840, 2160, 2560, 1440), isTrue);
      expect(sizer.onVideo(3840, 1608, 2560, 1440), isTrue);
      expect(sizer.fixed, (width: 2560, height: 1072));
    });
  });
}
