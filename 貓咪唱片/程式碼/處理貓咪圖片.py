#!/usr/bin/env python3
"""把「貓咪圖片」裡的六張圖去背、切格、對齊，存到「貓咪」資料夾給 App 用。
換圖之後重跑這個，再跑 build.sh。需要 Pillow 和 numpy。"""
from multiprocessing import Pool
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
SOURCE, OUT = HERE.parent / "貓咪圖片", HERE / "貓咪"
PX = 3                      # 每一點存幾個像素
CANVAS = (160, 104)         # 每一格的大小（點），要和 Cat.swift 一致
GROUND = 6                  # 腳底離下緣（點）
EAR = 27                    # 兩耳尖的距離統一成這麼寬（點）；下面各張的數字是原圖的耳距，調大貓就變小
EYE_X = 116                 # 睜眼的圖：眼睛統一放在這個位置（點）


def source(number):
    files = list(SOURCE.glob(f"*-{number}.png"))
    if number == 3:            # 睡覺圖：檔名有「睡」但沒編號的也算，用最新的那張
        files += [f for f in SOURCE.glob("*.png") if "睡" in f.name and f not in files and not f.stem[-2:-1] == "-"]
    return Image.open(max(files, key=lambda f: f.stat().st_mtime)).convert("RGBA")


def biggest(mask):
    """只留下貓身體那一塊（從圖中央往外找），去掉零星雜點。"""
    work = Image.fromarray((mask * 255).astype("uint8")).copy()  # 要複製，不然是唯讀的
    ImageDraw.floodfill(work, (work.width // 2, work.height // 2), 128)
    return np.array(work) == 128


def cut(image, scale, foggy=False):
    """去背並縮放。foggy：背景有白霧，沿著貓的描線從外面往內清。"""
    a = np.array(image).astype(float)
    if foggy:
        rgb, alpha = a[..., :3], a[..., 3:] / 255
        rgb = rgb * alpha + 255 * (1 - alpha)      # 先放回白底
        pale = (rgb.min(-1) > 236) & (rgb.max(-1) - rgb.min(-1) < 11)
        wall = Image.fromarray((~pale * 255).astype("uint8")).filter(ImageFilter.MaxFilter(3))
        wall = np.pad(np.array(wall), 1)           # 外面加一圈，從角落灌進去
        wall[1:3, :] = wall[-3:-1, :] = 0          # 格線
        wall[:, 1:9] = wall[:, -9:-1] = 0
        flood = Image.fromarray(np.where(wall > 0, 255, 0).astype("uint8")).copy()
        ImageDraw.floodfill(flood, (0, 0), 90)
        outside = Image.fromarray(((np.array(flood)[1:-1, 1:-1] == 90) * 255).astype("uint8")).filter(ImageFilter.MaxFilter(3))
        # 腿之間被圍起來的白底：下半部、幾乎純白、夠大塊的才算
        pure = ((rgb.min(-1) > 247) & (rgb.max(-1) - rgb.min(-1) < 5) * 1).astype("uint8") * 255
        pure = np.array(Image.fromarray(pure).filter(ImageFilter.MinFilter(5)).filter(ImageFilter.MaxFilter(7)))
        pure[:int(len(pure) * 0.78)] = 0
        outside = np.maximum(np.array(outside), pure)
        solid = Image.fromarray(255 - np.array(outside)).filter(ImageFilter.MinFilter(3)).filter(ImageFilter.MaxFilter(3))
        body = biggest(np.array(solid) > 0)
        soft = Image.fromarray((body * 255).astype("uint8")).filter(ImageFilter.GaussianBlur(0.9))
        a = resize(np.dstack([rgb, np.array(soft).astype(float)]), scale)
    else:
        a = resize(a, scale)                       # 先縮小再找輪廓，快很多
        a[..., 3] = np.clip((a[..., 3] - 25) / (245 - 25), 0, 1) * 255
        near = Image.fromarray((biggest(a[..., 3] > 110) * 255).astype("uint8")).filter(ImageFilter.MaxFilter(5))
        a[..., 3] *= np.array(near) > 0
    return a


def resize(a, scale):
    """用預乘透明度縮小，邊緣才不會出現髒髒的顏色。"""
    size = (round(a.shape[1] * scale), round(a.shape[0] * scale))
    k = a[..., 3:] / 255
    pre = np.dstack([a[..., :3] * k, a[..., 3:]])
    parts = [np.array(Image.fromarray(pre[..., i].astype("float32")).resize(size, Image.LANCZOS)) for i in range(4)]
    out = np.clip(np.dstack(parts), 0, 255)
    out[..., :3] = np.clip(out[..., :3] / np.maximum(out[..., 3:] / 255, 1e-3), 0, 255)
    return out


def eye(a):
    blue = (a[..., 2] > a[..., 0] + 35) & (a[..., 3] > 200)
    return np.where(blue)[1].mean()


def place(a, name, x, floor):
    """x：圖裡的這個位置（像素）要對到畫布的哪裡；floor：腳底的像素高度。"""
    w, h = CANVAS[0] * PX, CANVAS[1] * PX
    cat = Image.fromarray(a.round().astype("uint8"))
    page = Image.new("RGBA", (w, h))
    page.paste(cat, (round(x[1] * PX - x[0]), round(h - GROUND * PX - floor)))
    if name == "stand":
        peek(page)
    alpha = page.getchannel("A")
    box = alpha.getbbox()
    if box[0] <= 0 or box[1] <= 0 or box[2] >= w:
        print("注意：超出畫布", name, box)
    shadow = Image.new("RGBA", (w, h), (60, 40, 30, 0))   # 淡淡的陰影，白色桌面上也看得清楚
    shadow.putalpha(alpha.filter(ImageFilter.GaussianBlur(1.6 * PX)).point(lambda v: v * 0.38))
    Image.alpha_composite(shadow, page).save(OUT / f"{name}.png")
    print(name, box)


def peek(page):
    """從站著的圖剪出頭，沒歌詞時探頭用。大小要和 Cat.swift 的 headSize 一致。"""
    k = 4
    line = [(290, 60), (291, 130), (279, 140), (271, 156), (272, 171), (280, 190), (290, 225), (440, 225), (440, 60)]
    mask = Image.new("L", (page.width * k, page.height * k))
    ImageDraw.Draw(mask).polygon([(x * k, y * k) for x, y in line], fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(5 * k)).point(lambda v: 255 if v > 127 else 0)   # 把折線磨圓
    mask = mask.resize(page.size, Image.LANCZOS).filter(ImageFilter.GaussianBlur(1))
    head = page.copy()
    head.putalpha(Image.fromarray((np.array(page.getchannel("A")).astype(float) * np.array(mask) / 255).astype("uint8")))
    shadow = Image.new("RGBA", page.size, (60, 40, 30, 0))
    shadow.putalpha(head.getchannel("A").filter(ImageFilter.GaussianBlur(1.2 * PX)).point(lambda v: v * 0.4))
    Image.alpha_composite(shadow, head).crop((262, 78, 424, 204)).save(OUT / "peek.png")


def bottom(a):
    return np.where((a[..., 3] > 128).any(1))[0][-1] + 1


def main():
    OUT.mkdir(exist_ok=True)
    # 單張：編號、名稱、原圖兩耳尖距離、對齊方式
    stand = cut(source(1), EAR * PX / 345)
    stand_eye = eye(stand)
    place(stand, "stand", (stand_eye, EYE_X), bottom(stand))
    lie = cut(source(5), EAR * PX / 390)
    place(lie, "lie", (eye(lie), EYE_X), bottom(lie))
    # 伸懶腰：後腳的位置和站立時一樣
    stretch = cut(source(2), EAR * PX / 330)
    def hind(a):
        b = bottom(a)
        return np.where((a[b - 12:b - 2, :a.shape[1] // 2, 3] > 128).any(0))[0][0]
    place(stretch, "stretch", (hind(stretch), EYE_X - (stand_eye - hind(stand)) / PX), bottom(stretch))
    sleep = cut(source(3), EAR * PX / 362)
    columns = np.where((sleep[..., 3] > 128).any(0))[0]
    place(sleep, "sleep", ((columns[0] + columns[-1]) / 2, 77), bottom(sleep))
    # 連續動作：3x2 格，各格同時處理
    jobs = []
    for number, ear, foggy in [(4, 135, False), (6, 128, True)]:
        sheet = source(number)
        w, h = sheet.width / 3, sheet.height / 2
        for i in range(6):
            x, y = i % 3, i // 3
            jobs.append((sheet.crop((round(x * w), round(y * h), round((x + 1) * w), round((y + 1) * h))), EAR * PX / ear, foggy))
    with Pool(4) as pool:
        cells = pool.starmap(cut, jobs)
    for k in range(0, 12, 3):   # 同一列共用地面，騰空的那格才會真的離地
        floor = max(bottom(c) for c in cells[k:k + 3])
        for i in range(k, k + 3):
            place(cells[i], f"{'run' if i < 6 else 'walk'}{i % 6 + 1}", (eye(cells[i]), EYE_X), floor)


if __name__ == "__main__":
    main()
