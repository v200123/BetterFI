using SixLabors.ImageSharp.Formats;
using SixLabors.ImageSharp.Formats.Jpeg;
using SixLabors.ImageSharp.Formats.Png;
using SkiaSharp;

// macOS 仅为链接的通知器实现用到的截图接口。用 SkiaSharp 转码，不加载 Windows 截图服务。
namespace SixLabors.ImageSharp.PixelFormats
{
    /// <summary>共享通知载荷的像素类型标记。</summary>
    public readonly struct Rgb24;
}

namespace SixLabors.ImageSharp.Formats
{
    /// <summary>通道选择的附件格式。</summary>
    internal interface IImageEncoder
    {
        /// <summary>对应的 Skia 编码器。</summary>
        SKEncodedImageFormat Format { get; }
    }
}

namespace SixLabors.ImageSharp.Formats.Png
{
    /// <summary>飞书、OneBot 等使用无损附件。</summary>
    internal sealed class PngEncoder : IImageEncoder
    {
        /// <summary>PNG 格式。</summary>
        public SKEncodedImageFormat Format => SKEncodedImageFormat.Png;
    }
}

namespace SixLabors.ImageSharp.Formats.Webp
{
    /// <summary>Discord 的 WebP 附件。</summary>
    internal sealed class WebpEncoder : IImageEncoder
    {
        /// <summary>WebP 格式。</summary>
        public SKEncodedImageFormat Format => SKEncodedImageFormat.Webp;
    }
}

namespace SixLabors.ImageSharp.Formats.Jpeg
{
    /// <summary>默认附件与 Telegram 压缩参数。</summary>
    internal sealed class JpegEncoder : IImageEncoder
    {
        /// <summary>JPEG 格式。</summary>
        public SKEncodedImageFormat Format => SKEncodedImageFormat.Jpeg;
        /// <summary>编码质量。</summary>
        public int Quality { get; init; } = 90;
        /// <summary>从像素重新编码时始终去除源元数据。</summary>
        public bool SkipMetadata { get; init; } = true;
    }
}

namespace SixLabors.ImageSharp.Processing
{
    /// <summary>Telegram 对超限图片逐次缩小。</summary>
    internal static class ScreenshotProcessing
    {
        /// <summary>仅用于该通道自己的副本。</summary>
        public static void Mutate<T>(this Image<T> image, Action<Image<T>> change) => change(image);
    }
}

namespace SixLabors.ImageSharp
{
    /// <summary>只接受主程序提供的限尺寸 JPEG，内存中按通道转换格式。</summary>
    public sealed class Image<T> : IDisposable
    {
        /// <summary>当前截图像素。</summary>
        private SKBitmap _pixels;
        /// <summary>截图宽度。</summary>
        internal int Width => _pixels.Width;
        /// <summary>截图高度。</summary>
        internal int Height => _pixels.Height;

        /// <summary>接管本次转码使用的内存。</summary>
        private Image(SKBitmap pixels) => _pixels = pixels;

        /// <summary>先校验格式和尺寸，再解码图片。</summary>
        internal static Image<T> Decode(byte[] bytes)
        {
            if (bytes.Length > 4_000_000) throw new InvalidDataException();
            using var source = new SKMemoryStream(bytes);
            using var codec = SKCodec.Create(source);
            if (codec?.EncodedFormat != SKEncodedImageFormat.Jpeg ||
                codec.Info.Width is < 1 or > 1920 || codec.Info.Height is < 1 or > 1920)
                throw new InvalidDataException();
            return new(SKBitmap.Decode(codec) ?? throw new InvalidDataException());
        }

        /// <summary>隔离需要缩放的通道。</summary>
        internal Image<T> Clone() => new(_pixels.Copy());

        /// <summary>替换缩小后的图像，及时释放旧像素。</summary>
        internal void Resize(int width, int height)
        {
            var next = _pixels.Resize(new SKImageInfo(width, height), new SKSamplingOptions(SKFilterMode.Linear))
                ?? throw new InvalidDataException();
            _pixels.Dispose();
            _pixels = next;
        }

        /// <summary>将附件写入内存流。</summary>
        internal void Save(Stream stream, IImageEncoder encoder)
        {
            using var data = _pixels.Encode(encoder.Format, (encoder as JpegEncoder)?.Quality ?? 90)
                ?? throw new InvalidDataException();
            data.SaveTo(stream);
        }

        /// <summary>适配异步通知器的内存流调用。</summary>
        internal Task SaveAsync(Stream stream, IImageEncoder encoder)
        {
            Save(stream, encoder);
            return Task.CompletedTask;
        }

        /// <summary>写入 JPEG。</summary>
        internal void SaveAsJpeg(Stream stream) => Save(stream, new JpegEncoder());
        /// <summary>写入带压缩参数的 JPEG。</summary>
        internal Task SaveAsJpegAsync(Stream stream, JpegEncoder? encoder = null) => SaveAsync(stream, encoder ?? new JpegEncoder());
        /// <summary>写入 PNG。</summary>
        internal Task SaveAsPngAsync(Stream stream) => SaveAsync(stream, new PngEncoder());
        /// <summary>释放像素。</summary>
        public void Dispose() => _pixels.Dispose();
    }
}
