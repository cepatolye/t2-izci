#!/usr/bin/env python3
"""Dukascopy'den XAUUSD 1 dakikalik BID ve ASK mumlarini indirir.

Cikti: veri/XAUUSD_M1_YYYY-MM.csv.gz
Sutunlar: t (UTC unix saniye), bo,bh,bl,bc (bid OHLC), ao,ah,al,ac (ask OHLC), v (bid hacim)
Mevcut aylar tekrar indirilmez; sadece eksik aylar ve icinde bulunulan ay yenilenir.
"""
import concurrent.futures as cf
import csv
import datetime as dt
import gzip
import lzma
import os
import struct
import sys
import time
import urllib.error
import urllib.request

SYM = os.environ.get("SYM", "XAUUSD")
BAS = dt.date.fromisoformat(os.environ.get("BASLANGIC", "2024-01-01"))
URL = "https://datafeed.dukascopy.com/datafeed/{s}/{y}/{m:02d}/{d:02d}/{side}_candles_min_1.bi5"
CIKTI = os.environ.get("CIKTI", "veri")


EKSIK = []


def indir(url):
    for k in range(14):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return b""
            time.sleep(3 + k * 4)
        except Exception:
            time.sleep(3 + k * 4)
    EKSIK.append(url)
    print("UYARI indirilemedi:", url, flush=True)
    return None


def coz(ham, gun):
    if ham is None:
        return None
    if not ham:
        return []
    veri = lzma.decompress(ham)
    t0 = int(dt.datetime(gun.year, gun.month, gun.day, tzinfo=dt.timezone.utc).timestamp())
    satir = []
    for i in range(0, len(veri) - 23, 24):
        sn, o, c, l, h, v = struct.unpack(">5if", veri[i:i + 24])
        satir.append((t0 + sn, o, h, l, c, v))
    return satir


def gun_cek(gun):
    out = {}
    for side in ("BID", "ASK"):
        url = URL.format(s=SYM, y=gun.year, m=gun.month - 1, d=gun.day, side=side)
        out[side] = coz(indir(url), gun)
    return gun, out


ALT = float(os.environ.get("FIYAT_MIN", "500"))
UST = float(os.environ.get("FIYAT_MAX", "20000"))


def olcek_bul(ornek):
    # Varsayilan altin (500-20000 $); diger semboller FIYAT_MIN/FIYAT_MAX ile
    for bolen in (1000, 100, 100000, 10, 1):
        if ALT <= ornek / bolen <= UST:
            return bolen
    return 1000


def ay_yaz(yil, ay, gunler_veri):
    rows = []
    bolen = None
    eksik_gun = 0
    for gun in sorted(gunler_veri):
        b = gunler_veri[gun]["BID"]
        if b is None or gunler_veri[gun]["ASK"] is None:
            eksik_gun += 1
            continue
        a = {r[0]: r for r in gunler_veri[gun]["ASK"]}
        for r in b:
            if r[5] <= 0:  # hacimsiz (kapali piyasa) dakika
                continue
            ar = a.get(r[0])
            if ar is None:
                continue
            if bolen is None:
                bolen = olcek_bul(r[4])
            f = lambda x: round(x / bolen, 3)
            rows.append((r[0], f(r[1]), f(r[2]), f(r[3]), f(r[4]),
                         f(ar[1]), f(ar[2]), f(ar[3]), f(ar[4]), round(r[5], 4)))
    if not rows or eksik_gun > 2:
        # 2'den fazla eksik gunlu ay yazilmaz; sonraki calismada yeniden denenir
        if eksik_gun:
            print("%04d-%02d: %d gun eksik, ay yazilmadi" % (yil, ay, eksik_gun), flush=True)
        return 0
    if eksik_gun:
        print("%04d-%02d: %d gun eksik, ay yine de yazildi" % (yil, ay, eksik_gun), flush=True)
    os.makedirs(CIKTI, exist_ok=True)
    yol = os.path.join(CIKTI, "%s_M1_%04d-%02d.csv.gz" % (SYM, yil, ay))
    with gzip.open(yol, "wt", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["t", "bo", "bh", "bl", "bc", "ao", "ah", "al", "ac", "v"])
        w.writerows(rows)
    return len(rows)


def main():
    bugun = dt.datetime.now(dt.timezone.utc).date()
    son = bugun - dt.timedelta(days=1)
    # AY_BAS / AY_SON (YYYY-MM) ile aralik daraltilabilir (paralel isler icin)
    ab = os.environ.get("AY_BAS")
    ason = os.environ.get("AY_SON")
    g = dt.date.fromisoformat(ab + "-01") if ab else BAS
    if ason:
        y, m = map(int, ason.split("-"))
        sonraki = dt.date(y + (m == 12), m % 12 + 1, 1)
        son = min(son, sonraki - dt.timedelta(days=1))
    aylar = {}
    while g <= son:
        aylar.setdefault((g.year, g.month), []).append(g)
        g += dt.timedelta(days=1)
    for (y, m), gunler in sorted(aylar.items()):
        yol = os.path.join(CIKTI, "%s_M1_%04d-%02d.csv.gz" % (SYM, y, m))
        guncel_ay = (y, m) == (bugun.year, bugun.month) or (y, m) == (son.year, son.month)
        if os.path.exists(yol) and not guncel_ay:
            continue
        gunler = [x for x in gunler if x.weekday() != 5]  # cumartesi bos
        sonuc = {}
        with cf.ThreadPoolExecutor(max_workers=3) as ex:
            for gun, d in ex.map(gun_cek, gunler):
                sonuc[gun] = d
        n = ay_yaz(y, m, sonuc)
        print("%04d-%02d: %d dakika" % (y, m, n), flush=True)


if __name__ == "__main__":
    sys.exit(main())
