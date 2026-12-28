"""把單張貓咪圖彎一彎、壓一壓，做出中間的姿勢。給「處理貓咪圖片.py」用。
座標都是像素、原點在左上；圖是 (高, 寬, 4) 的浮點陣列。"""
import numpy as np


def sample(a, x, y):
    """在 (x, y) 取色，雙線性內插；用預乘透明度，邊緣才乾淨。"""
    h, w = a.shape[:2]
    k = a[..., 3:] / 255
    pre = np.dstack([a[..., :3] * k, a[..., 3:]])
    inside = (x >= 0) & (y >= 0) & (x <= w - 1.001) & (y <= h - 1.001)
    x, y = np.clip(x, 0, w - 1.001), np.clip(y, 0, h - 1.001)
    x0, y0 = x.astype(int), y.astype(int)
    fx, fy = (x - x0)[..., None], (y - y0)[..., None]
    out = (pre[y0, x0] * (1 - fx) + pre[y0, x0 + 1] * fx) * (1 - fy) + (pre[y0 + 1, x0] * (1 - fx) + pre[y0 + 1, x0 + 1] * fx) * fy
    out *= inside[..., None]
    out[..., :3] = np.clip(out[..., :3] / np.maximum(out[..., 3:] / 255, 1e-3), 0, 255)
    return out


def bend(a, start, heading, length, turn):
    """沿著脊椎彎曲：start 之前（後腳那端）不動，往 heading 度的方向走 length 之後，整段抬高 turn 度，中間平滑彎過去。"""
    if abs(turn) < 0.01:
        return a.copy()
    h, w = a.shape[:2]
    qx, qy = np.meshgrid(np.arange(w, dtype=float) - start[0], start[1] - np.arange(h, dtype=float))   # y 朝上
    s = np.linspace(0, length, 90)
    t = s / length
    angle = np.radians(heading) + np.radians(turn) * t * t * (3 - 2 * t)
    step = s[1]
    cx = np.concatenate([[0], np.cumsum(np.cos((angle[1:] + angle[:-1]) / 2) * step)])
    cy = np.concatenate([[0], np.cumsum(np.sin((angle[1:] + angle[:-1]) / 2) * step)])
    along, side = np.zeros((h, w)), np.zeros((h, w))
    done = np.zeros((h, w), bool)
    ahead = qx * np.cos(angle[0]) + qy * np.sin(angle[0])
    still = ahead <= 0
    along[still], side[still], done[still] = ahead[still], (-qx * np.sin(angle[0]) + qy * np.cos(angle[0]))[still], True
    for i in range(1, len(s)):
        dx, dy = qx - cx[i], qy - cy[i]
        now = dx * np.cos(angle[i]) + dy * np.sin(angle[i])
        hit = ~done & (now <= 0)                       # 剛好落在這一小段
        f = ahead[hit] / np.maximum(ahead[hit] - now[hit], 1e-6)
        along[hit] = s[i - 1] + f * step
        side[hit] = (-dx * np.sin(angle[i]) + dy * np.cos(angle[i]))[hit]
        done |= hit
        ahead = now
    rest = ~done
    along[rest], side[rest] = length + ahead[rest], (-dx * np.sin(angle[-1]) + dy * np.cos(angle[-1]))[rest]
    c, n = np.cos(np.radians(heading)), np.sin(np.radians(heading))
    return sample(a, start[0] + along * c - side * n, start[1] - (along * n + side * c))


def crouch(a, ground, legs, front, back, x0, x1, squash=1.0):
    """蹲低：腿（高 legs）被壓短，front／back 是前後半身各降低多少；squash 是身體再壓扁一點。x0、x1 是後腳和前腳的位置。"""
    h, w = a.shape[:2]
    x, y = np.meshgrid(np.arange(w, dtype=float), np.arange(h, dtype=float))
    t = np.clip((x - x0) / (x1 - x0), 0, 1)
    t = t * t * (3 - 2 * t)
    drop = back + (front - back) * t
    belly = ground - legs                              # 腿的上緣
    low = belly + drop                                 # 降低後的位置
    body = belly - (low - y) / squash
    leg = belly + (y - low) * legs / np.maximum(legs - drop, 1)
    return sample(a, x, np.where(y < low, body, leg))


def turn(a, center, degrees, dy=0.0, size=1.0):
    """繞著 center 轉（正的是逆時針），再往下移 dy。"""
    h, w = a.shape[:2]
    x, y = np.meshgrid(np.arange(w, dtype=float), np.arange(h, dtype=float))
    c, s = np.cos(np.radians(degrees)), np.sin(np.radians(degrees))
    dx, dyy = (x - center[0]) / size, (y - center[1] - dy) / size
    return sample(a, center[0] + dx * c - dyy * s, center[1] + dx * s + dyy * c)
