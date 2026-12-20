"""Generate Glow Island's macOS icon and installer backgrounds with Pillow."""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter


def app_icon() -> Image.Image:
    image = Image.new("RGBA", (1024, 1024))
    draw = ImageDraw.Draw(image)
    draw.rounded_rectangle((96, 96, 927, 927), radius=195, fill="#101320", outline="#333a50", width=5)
    glow = Image.new("RGBA", image.size)
    ImageDraw.Draw(glow).rounded_rectangle(
        (227, 383, 797, 641), radius=129, outline="#735af5", width=30
    )
    image.alpha_composite(glow.filter(ImageFilter.GaussianBlur(24)))
    draw = ImageDraw.Draw(image)
    draw.rounded_rectangle((227, 383, 797, 641), radius=129, fill="#111625", outline="#b8c6fa", width=11)
    draw.ellipse((485, 485, 539, 539), fill="#74f4ca")
    return image


def main() -> None:
    assets = Path(__file__).resolve().parents[1] / "Assets" / "Brand"
    assets.mkdir(parents=True, exist_ok=True)
    icon = app_icon()
    icon.save(assets / "GlowIsland.icns", format="ICNS")
    for multiplier, suffix in ((1, ""), (2, "@2x")):
        background = Image.new("RGB", (660 * multiplier, 400 * multiplier), "#111522")
        draw = ImageDraw.Draw(background)
        draw.line([(277 * multiplier, 202 * multiplier), (383 * multiplier, 202 * multiplier)],
                  fill="#9bafda", width=4 * multiplier)
        draw.polygon([(383 * multiplier, 202 * multiplier), (366 * multiplier, 192 * multiplier),
                      (366 * multiplier, 212 * multiplier)], fill="#9bafda")
        background.save(assets / f"dmg-background{suffix}.png")
    for path in (assets.parent.parent / "ios").glob("*/Assets.xcassets/AppIcon.appiconset/*.png"):
        with Image.open(path) as previous:
            size = previous.size
        foreground = Image.new("RGBA", icon.size, "#101320")
        foreground.alpha_composite(icon)
        foreground.convert("RGB").resize(size, Image.Resampling.LANCZOS).save(path)


if __name__ == "__main__":
    main()
