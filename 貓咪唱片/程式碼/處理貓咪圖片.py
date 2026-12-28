#!/usr/bin/env python3
"""把「貓咪圖片」裡的圖去背、切格、對齊，存到「貓咪」資料夾給 App 用。
換圖之後重跑這個，再跑 build.sh。需要 Pillow 和 numpy。"""
from multiprocessing import Pool
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter
import 貓咪變形 as warp

HERE = Path(__file__).resolve().parent
SOURCE, OUT = HERE.parent / "貓咪圖片", HERE / "貓咪"
PX = 3                      # 每一點存幾個像素
CANVAS = (160, 122)         # 每一格的大小（點），要和 Cat.swift 一致
GROUND = 6                  # 腳底離下緣（點）
EAR = 27                    # 兩耳尖的距離統一成這麼寬（點）；下面各張的數字是原圖的耳距，調大貓就變小
EYE_X = 116                 # 睜眼的圖：眼睛統一放在這個位置（點）
WALL_X = 138                # 抓牆壁時腳掌的位置（點），要和 Cat.swift 一致


def source(number):
    files = list(SOURCE.glob(f"*-{number}.png"))
    if number == 3:            # 睡覺圖：檔名有「睡」但沒編號的也算，用最新的那張
        files += [f for f in SOURCE.glob("*.png") if "睡" in f.name and f not in files and not f.stem[-2:-1] == "-"]
    return Image.open(max(files, key=lambda f: f.stat().st_mtime)).convert("RGBA")


def biggest(mask):
    """只留下貓身體那一塊（從最靠近圖中央的地方往外找），去掉零星雜點。"""
    work = Image.fromarray((mask * 255).astype("uint8")).copy()  # 要複製，不然是唯讀的
    # 先縮掉幾圈，中央附近的小雜點才不會被當成貓
    core = np.array(work.filter(ImageFilter.MinFilter(9))) > 0
    ys, xs = np.where(core)
    k = ((xs - work.width // 2) ** 2 + (ys - work.height // 2) ** 2).argmin()
    ImageDraw.floodfill(work, (int(xs[k]), int(ys[k])), 128)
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


# 有「連續-動作名.png」（2x2 四格）的動作就逐格播放，沒有就用單張
LOOPS = {"舔掌": "lickPaw", "舔背": "lickBack", "舔胸": "lickChest", "舔腳": "lickFoot", "抓牆": "scratch",
         "招手": "wave", "打哈欠": "yawn", "翻肚": "roll", "翹屁股": "pounce", "伸懶腰": "stretch"}


def fur(a):
    """淺色毛的平均顏色"""
    rgb = a[..., :3]
    return rgb[(a[..., 3] > 240) & (rgb.min(-1) > 185) & (rgb[..., 0] >= rgb[..., 2])].mean(0)


def tone(a, like):
    """把毛色調成和 like 一樣，不同次生成的圖才不會忽冷忽暖。"""
    out = a.copy()
    out[..., :3] = np.clip(a[..., :3] * (fur(like) / fur(a)), 0, 255)
    return out


def quarters(path):
    """把 2x2 的圖切成四張；貓沒有剛好在正中間分開時，從最空的地方切。四張一樣大，貓的相對位置不變。"""
    sheet = Image.open(path).convert("RGBA")
    solid = np.array(sheet.getchannel("A")) > 60
    def gap(count):
        n = len(count)
        near = np.arange(int(n * 0.4), int(n * 0.6))
        empty = near[count[near] <= count[near].min() + 2]
        middle = n // 2
        return middle if middle in empty else int(empty[len(empty) // 2])
    x, y = gap(solid.sum(0)), gap(solid.sum(1))
    if (x, y) == (sheet.width // 2, sheet.height // 2):
        return [sheet.crop((a * x, b * y, (a + 1) * x, (b + 1) * y)) for b in (0, 1) for a in (0, 1)]
    return [sheet.crop(box) for box in ((0, 0, x, y), (x, 0, sheet.width, y), (0, y, x, sheet.height), (x, y, sheet.width, sheet.height))]


def animate(singles, like):
    found = [(SOURCE / f"連續-{zh}.png", name) for zh, name in LOOPS.items() if (SOURCE / f"連續-{zh}.png").exists()]
    jobs = []
    for path, name in found:
        parts = quarters(path)
        rows = np.where((np.array(parts[0].getchannel("A")) > 128).any(1))[0]
        # 大小照單張的那個姿勢（用高度比）
        target = singles[name]
        scale = (bottom(target) - np.where((target[..., 3] > 128).any(1))[0][0]) / (rows[-1] - rows[0] + 1)
        if name == "scratch":
            scale *= 1.2          # 站直的那張頭畫得比較小，放大到和平常一樣
        jobs += [(part, scale, True) for part in parts]
    if not jobs:
        return {}
    with Pool(4) as pool:
        cells = [tone(c, like) for c in pool.starmap(cut, jobs)]
    for i, (_, name) in enumerate(found):
        four = cells[i * 4:i * 4 + 4]
        both = np.maximum.reduce([c[..., 3] for c in four]) > 128   # 四格用同一個基準，才不會抖動
        columns, floor = np.where(both.any(0))[0], np.where(both.any(1))[0][-1] + 1
        x = (columns[-1], WALL_X) if name == "scratch" else ((columns[0] + columns[-1]) / 2, 80)
        for k, cell in enumerate(four):
            place(cell, f"{name}{k + 1}", x, floor)
    return {name: cells[i * 4:i * 4 + 4] for i, (_, name) in enumerate(found)}


def between(stand, lie, roll):
    """沒有原圖的過渡姿勢：用彎曲和壓低，從現有的圖做出來。"""
    w, h, floor = CANVAS[0] * PX + 60, CANVAS[1] * PX + 60, CANVAS[1] * PX + 30

    def page(a, x, to):            # 放到大一點的紙上，橫向位置和畫布一致
        paper = Image.new("RGBA", (w, h))
        paper.paste(Image.fromarray(a.round().astype("uint8")), (round(to - x), floor - bottom(a)))
        return np.array(paper).astype(float)

    def right(a):
        return np.where((a[..., 3] > 128).any(0))[0][-1]

    def save(a, name, shift=0):
        place(a, name, (-shift, 0), bottom(a))

    up = lambda y: floor - y       # 離地多高
    st = page(stand, eye(stand), EYE_X * PX)
    # 站起身：用畫好的四格，中間再各補一格彎一點點的，動起來比較順。最前面一直貼著牆
    frames = [warp.crouch(st, floor, 30, 9, 3, 150, 320, 0.985)]          # 先蹲一下
    sizes = [0.595, 0.58, 0.565, 0.55]                                    # 慢慢接到抓牆那張的大小
    extra = [(200, 105, 5, 13), (245, 75, 35, 9), (250, 80, 52, 6), None]    # 從哪裡開始彎（x、離地）、身體方向、彎幾度
    with Pool(4) as pool:
        rising = pool.starmap(cut, [(part, size, True) for part, size in zip(quarters(SOURCE / "連續-站起身.png"), sizes)])
    for cell, more in zip(rising, extra):
        a = page(tone(cell, stand), right(cell), WALL_X * PX)
        frames.append(a)
        if more:
            frames.append(warp.bend(a, (more[0], up(more[1])), more[2], 100, more[3]))
    for k, a in enumerate(frames):
        save(a, f"rear{k + 1}", min(0, WALL_X * PX + 2 - right(a)))
    # 起床：用畫好的四格，大小和趴著那張一樣；後腳撐起來之前多補一格半蹲
    def span(a):
        columns = np.where((a[..., 3] > 128).any(0))[0]
        return columns[-1] - columns[0] + 1
    parts = quarters(SOURCE / "連續-起床.png")
    size = span(lie) / span(np.array(parts[0]))
    with Pool(4) as pool:
        cells = [tone(c, stand) for c in pool.starmap(cut, [(part, size, True) for part in parts])]
    middle = eye(cells[3])      # 四格用同一個位置，腳才不會滑
    lying, half, front, high = [page(c, middle, EYE_X * PX) for c in cells]
    for k, a in enumerate([lying, half, front, warp.crouch(high, floor, 30, 1, 13, 150, 320, 0.98), high]):
        save(a, f"up{k + 1}")
    # 坐下：屁股先放低
    for k, back in enumerate((11, 24, 29)):
        save(warp.crouch(st, floor, 30, 1, back, 150, 330, 1 - k * 0.02), f"sit{k + 1}")
    # 翻過去：滾過頭一點再晃回來
    columns = np.where((roll[..., 3] > 128).any(0))[0]
    ro = page(roll, (columns[0] + columns[-1]) / 2, 240)
    for k, angle in enumerate((-24, -10, 5, -2)):
        save(warp.turn(ro, (240, up(80)), angle), f"over{k + 1}")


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
    # 醒來後的各種動作：編號、名稱、在原圖裡的範圍（比例）、縮放後整張圖的寬度
    tricks = [(7, "wave", (0, 0, .33, .478), 891), (7, "lickPaw", (.331, 0, .654, .478), 891), (7, "roll", (.652, 0, 1, .469), 891),
              (7, "yawn", (0, .478, .326, 1), 891), (7, "pounce", (.329, .478, .656, 1), 891), (7, "scratch", (.6445, .469, 1, 1), 891),
              (8, "lickBack", (0, 0, .333, 1), 940), (8, "lickChest", (.333, 0, .667, 1), 940), (8, "lickFoot", (.667, 0, 1, 1), 940)]
    sheets = {n: source(n) for n in (7, 8)}
    for number, _, (x0, y0, x1, y1), width in tricks:
        w, h = sheets[number].size
        jobs.append((sheets[number].crop((round(x0 * w), round(y0 * h), round(x1 * w), round(y1 * h))), width / w, True))
    with Pool(4) as pool:
        cells = pool.starmap(cut, jobs)
    for k in range(0, 12, 3):   # 同一列共用地面，騰空的那格才會真的離地
        floor = max(bottom(c) for c in cells[k:k + 3])
        for i in range(k, k + 3):
            place(cells[i], f"{'run' if i < 6 else 'walk'}{i % 6 + 1}", (eye(cells[i]), EYE_X), floor)
    singles = dict(zip([t[1] for t in tricks], cells[12:]))
    singles["stretch"] = stretch
    loops = animate(singles, stand)
    between(stand, lie, loops["roll"][0])
    for name, cell in list(singles.items())[:-1]:
        columns = np.where((cell[..., 3] > 128).any(0))[0]
        if name == "scratch":      # 腳掌對到走路時臉的最前面，走到牆邊剛好抓得到
            place(cell, name, (columns[-1], WALL_X), bottom(cell))
        else:
            place(cell, name, ((columns[0] + columns[-1]) / 2, 80), bottom(cell))


if __name__ == "__main__":
    main()
