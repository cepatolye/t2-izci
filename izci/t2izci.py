#!/usr/bin/env python3
"""T2 izci — Altın 1s Donchian(96) kırılımı + günlük 20 gün momentum filtresi (Mühür 2, geçen strateji).

Yalnız standart kütüphane. Veri: Dukascopy (XAUUSD bid/ask). haberbot.py içinden thread olarak çalışır,
tek başına da çalıştırılabilir:  python t2izci.py   (durumu yazar, bildirim atmaz)

Kurallar (geri testteki seçilen ayar):
  Yön     : son kapanmış günlük (UTC) kapanış > 20 gün önceki -> sadece long; küçükse sadece short
  Giriş   : son 96 kapanmış 1s mumun en yüksek tepesine BUY STOP (short: en düşük dibe SELL STOP)
  Stop    : D = 2 x ATR14(1s)  (D < 10 $ ise 10 $; D > 60 $ ise işlem yok)
  Takip   : her 1s kapanışta stop = max(stop, son 12 mumun en düşük dibi)  (short tersi)
  Çıkış   : stop ya da 120 saat; hedef yok
  Tekrar  : çıkıştan sonra aynı yöne yeni giriş için önce bir 1s kapanış 12 mumluk kanalın içine dönmeli
Fiyatlar Dukascopy orta fiyatıdır; Monstrade fiyatı birkaç 10 cent farklı olabilir.
"""
import datetime as dt
import json
import lzma
import os
import struct
import threading
import time
import urllib.error
import urllib.request

SYM = "XAUUSD"
N, M, K_ATR, MAX_SAAT = 96, 12, 2.0, 120
D_ALT, D_UST = 10.0, 60.0
DURUM = os.path.expanduser("~/t2_durum.json")
ONBELLEK = os.path.expanduser("~/t2_veri")
DENEME = 9
URL = "https://datafeed.dukascopy.com/datafeed/{s}/{y}/{m:02d}/{d:02d}/"
UTC = dt.timezone.utc


# ───────────── veri ─────────────

def _indir(url):
    hata = None
    for k in range(DENEME):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return b""
            hata = "HTTP %s" % e.code
            time.sleep(min(90, 3 * 2 ** k))
        except Exception as e:
            hata = "%s: %s" % (type(e).__name__, e)
            time.sleep(min(90, 3 * 2 ** k))
    print("T2 indirme hatası:", hata, "|", url.split("datafeed/")[-1], flush=True)
    return None


def _olcek(x):
    for b in (1000, 100, 100000, 10):
        if 500 <= x / b <= 20000:
            return b
    return 1000


def gun_dakika(gun):
    """Tamamlanmış bir günün 1dk mid mumları: [(t, o, h, l, c)]. Diskte önbelleklenir."""
    os.makedirs(ONBELLEK, exist_ok=True)
    yol = os.path.join(ONBELLEK, gun.isoformat() + ".json")
    if os.path.exists(yol):
        with open(yol) as f:
            return [tuple(x) for x in json.load(f)]
    taban = URL.format(s=SYM, y=gun.year, m=gun.month - 1, d=gun.day)
    ham = {}
    for yan in ("BID", "ASK"):
        b = _indir(taban + yan + "_candles_min_1.bi5")
        if b is None:
            return None  # ağ hatası: önbelleğe yazma, sonra tekrar dene
        ham[yan] = b
    t0 = int(dt.datetime(gun.year, gun.month, gun.day, tzinfo=UTC).timestamp())
    sat = {}
    for yan, b in ham.items():
        if not b:
            continue
        v = lzma.decompress(b)
        for i in range(0, len(v) - 23, 24):
            sn, o, c, l, h, vol = struct.unpack(">5if", v[i:i + 24])
            sat.setdefault(t0 + sn, {})[yan] = (o, h, l, c, vol)
    out = []
    bolen = None
    for t in sorted(sat):
        d = sat[t]
        if "BID" not in d or "ASK" not in d or d["BID"][4] <= 0:
            continue
        bolen = bolen or _olcek(d["BID"][3])
        out.append((t,) + tuple(round((d["BID"][q] + d["ASK"][q]) / 2 / bolen, 3) for q in range(4)))
    with open(yol, "w") as f:
        json.dump(out, f)
    return out


def saat_tick(saat):
    """Tamamlanmış bir saatin tick verisinden mid OHLC: (t, o, h, l, c) ya da None."""
    os.makedirs(ONBELLEK, exist_ok=True)
    yol = os.path.join(ONBELLEK, saat.strftime("%Y-%m-%dT%H") + ".json")
    if os.path.exists(yol):
        with open(yol) as f:
            x = json.load(f)
            return tuple(x) if x else None
    url = URL.format(s=SYM, y=saat.year, m=saat.month - 1, d=saat.day) + "%02dh_ticks.bi5" % saat.hour
    b = _indir(url)
    if b is None:
        return None
    sonuc = None
    if b:
        v = lzma.decompress(b)
        fiyat = []
        for i in range(0, len(v) - 19, 20):
            ms, ask, bid, av, bv = struct.unpack(">3I2f", v[i:i + 20])
            fiyat.append((ask + bid) / 2)
        if fiyat:
            bolen = _olcek(fiyat[0])
            fiyat = [p / bolen for p in fiyat]
            sonuc = (int(saat.timestamp()), round(fiyat[0], 3), round(max(fiyat), 3), round(min(fiyat), 3),
                     round(fiyat[-1], 3))
    with open(yol, "w") as f:
        json.dump(sonuc, f)
    return sonuc


def saatlik_seri(simdi):
    """Son ~30 günün kapanmış 1s mid mumları ve günlük kapanışlar."""
    bugun = simdi.date()
    saatler, gunluk = {}, []
    for geri in range(32, 0, -1):
        gun = bugun - dt.timedelta(days=geri)
        if gun.weekday() == 5:
            continue
        dk = gun_dakika(gun)
        if dk is None:
            return None, None
        if not dk:
            continue
        for t, o, h, l, c in dk:
            s = t - t % 3600
            if s not in saatler:
                saatler[s] = [o, h, l, c]
            else:
                x = saatler[s]; x[1] = max(x[1], h); x[2] = min(x[2], l); x[3] = c
        gunluk.append((gun, dk[-1][4]))
    # bugünün tamamlanmış saatleri (tick dosyaları)
    bas = dt.datetime(bugun.year, bugun.month, bugun.day, tzinfo=UTC)
    for hh in range(simdi.hour):
        x = saat_tick(bas + dt.timedelta(hours=hh))
        if x:
            saatler[x[0]] = list(x[1:])
    seri = [(t,) + tuple(saatler[t]) for t in sorted(saatler)]
    return seri, gunluk


# ───────────── strateji ─────────────

def atr14(seri):
    tr = []
    for i, (t, o, h, l, c) in enumerate(seri):
        pc = seri[i - 1][4] if i else c
        tr.append(max(h - l, abs(h - pc), abs(l - pc)))
    if len(tr) < 14:
        return None
    a = sum(tr[:14]) / 14
    for x in tr[14:]:
        a += (x - a) / 14
    return a


def filtre(gunluk, saat_bas):
    """saat_bas anından önce kapanmış günlük kapanışlarla yön"""
    gecmis = [c for g, c in gunluk if dt.datetime(g.year, g.month, g.day, tzinfo=UTC).timestamp() + 86400 <= saat_bas]
    if len(gecmis) < 21:
        return 0
    return 1 if gecmis[-1] > gecmis[-21] else (-1 if gecmis[-1] < gecmis[-21] else 0)


def adim(durum, seri, gunluk, bildir_fn):
    """Yeni kapanmış her 1s mumu sırayla işler. bildir_fn(baslik, icerik)"""
    son = durum.get("son_t", 0)
    yeni = [i for i, b in enumerate(seri) if b[0] > son]
    for i in yeni:
        if i < N + 20:
            durum["son_t"] = seri[i][0]
            continue
        t, o, h, l, c = seri[i]
        saat_tr = dt.datetime.fromtimestamp(t + 3600, UTC) + dt.timedelta(hours=3)  # mumun kapanış saati (TR)
        poz = durum.get("poz")
        yeni_giris = False
        # 1) bekleyen emir bu mumda doldu mu?
        bek = durum.get("bek")
        if poz is None and bek:
            d, lv, D = bek["d"], bek["lv"], bek["D"]
            if (d == 1 and h >= lv) or (d == -1 and l <= lv):
                giris = max(lv, o) if d == 1 else min(lv, o)
                poz = {"d": d, "giris": giris, "stop": giris - d * D, "D": D, "acilis_i": t}
                durum["poz"] = poz
                durum["bek"] = None
                yeni_giris = True
                bildir_fn("🟢 T2 · Altın · GİRİŞ " + ("LONG" if d == 1 else "SHORT"),
                          "Emir doldu ~%.2f · stop %.2f (risk ~%.0f $/0,01 lot) · hedef yok, stop saatlik takip"
                          % (giris, poz["stop"], D))
        # 2) açık pozisyon: stop / zaman / takip
        if poz:
            d = poz["d"]
            vuruldu = not yeni_giris and ((d == 1 and l <= poz["stop"]) or (d == -1 and h >= poz["stop"]))
            saat_say = int((t - poz["acilis_i"]) // 3600)
            if vuruldu or saat_say >= MAX_SAAT:
                cik = poz["stop"] if vuruldu else c
                R = d * (cik - poz["giris"]) / poz["D"]
                bildir_fn("🔻 T2 · Altın · ÇIKIŞ (%s)" % ("stop" if vuruldu else "120 saat"),
                          "Çıkış ~%.2f · sonuç %+.2fR (~%+.0f $/0,01 lot)" % (cik, R, R * poz["D"]))
                durum.setdefault("islemler", []).append({"t": t, "d": d, "R": round(R, 3)})
                durum["poz"] = None
                durum["ok"][str(d)] = False
                poz = None
            else:
                pencere = seri[max(0, i - M + 1):i + 1]
                yeni_stop = max(poz["stop"], min(x[3] for x in pencere)) if d == 1 else \
                    min(poz["stop"], max(x[2] for x in pencere))
                if abs(yeni_stop - poz["stop"]) >= 0.5:
                    poz["stop"] = yeni_stop
                    bildir_fn("🔧 T2 · Altın · STOPU ÇEK", "Yeni stop %.2f (giriş %.2f)" % (yeni_stop, poz["giris"]))
                if saat_tr.weekday() == 4 and saat_tr.hour >= 22:
                    bildir_fn("⚠️ T2 · Altın · CUMA", "Pozisyonu 23:00'ten önce kapat (hafta sonuna taşınmaz)")
        # 3) yeniden giriş izni
        for dd in (1, -1):
            if not durum["ok"][str(dd)]:
                onceki = seri[max(0, i - M):i]
                if onceki and ((dd == 1 and c < max(x[2] for x in onceki)) or
                               (dd == -1 and c > min(x[3] for x in onceki))):
                    durum["ok"][str(dd)] = True
        # 4) bir sonraki saat için bekleyen emir
        if durum.get("poz") is None:
            d = filtre(gunluk, t + 3600)
            yeni_bek = None
            if d and durum["ok"][str(d)]:
                pen = seri[i - N + 1:i + 1]
                lv = max(x[2] for x in pen) if d == 1 else min(x[3] for x in pen)
                a = atr14(seri[:i + 1])
                if a:
                    D = max(K_ATR * a, D_ALT)
                    if K_ATR * a <= D_UST:
                        yeni_bek = {"d": d, "lv": round(lv, 2), "D": round(D, 2)}
            eski = durum.get("bek")
            durum["bek"] = yeni_bek
            imza = None if yeni_bek is None else (yeni_bek["d"], yeni_bek["lv"])
            if imza != durum.get("bildirilen"):
                if yeni_bek:
                    tur = "BUY STOP" if yeni_bek["d"] == 1 else "SELL STOP"
                    bildir_fn("📌 T2 · Altın · %s %.2f" % (tur, yeni_bek["lv"]),
                              "Emri koy/güncelle: %s %.2f · SL %.2f (~%.0f $/0,01 lot) · TP yok"
                              % (tur, yeni_bek["lv"], yeni_bek["lv"] - yeni_bek["d"] * yeni_bek["D"], yeni_bek["D"]))
                elif eski:
                    bildir_fn("✖️ T2 · Altın · EMRİ SİL", "Koşul bozuldu (yön filtresi/tekrar giriş kuralı)")
                durum["bildirilen"] = imza
        durum["son_t"] = t
    return durum


def durum_yukle():
    try:
        with open(DURUM) as f:
            return json.load(f)
    except Exception:
        return {"ok": {"1": True, "-1": True}}


def durum_kaydet(d):
    with open(DURUM, "w") as f:
        json.dump(d, f)


def dongu(bildir_fn, aralik=120):
    durum = durum_yukle()
    ilk = "son_t" not in durum
    while True:
        try:
            simdi = dt.datetime.now(UTC)
            seri, gunluk = saatlik_seri(simdi)
            if seri:
                # ilk çalıştırmada geçmişi sessizce işle, sadece güncel durumu bildir
                fn = (lambda a, b: None) if ilk else bildir_fn
                durum = adim(durum, seri, gunluk, fn)
                if ilk:
                    ilk = False
                    p, b = durum.get("poz"), durum.get("bek")
                    if p:
                        bildir_fn("ℹ️ T2 · Altın · AÇIK POZİSYON (sanal)",
                                  "%s ~%.2f · güncel stop %.2f" % ("LONG" if p["d"] == 1 else "SHORT", p["giris"], p["stop"]))
                    elif b:
                        tur = "BUY STOP" if b["d"] == 1 else "SELL STOP"
                        bildir_fn("📌 T2 · Altın · %s %.2f" % (tur, b["lv"]),
                                  "Emri koy: %s %.2f · SL %.2f (~%.0f $/0,01 lot) · TP yok"
                                  % (tur, b["lv"], b["lv"] - b["d"] * b["D"], b["D"]))
                    else:
                        bildir_fn("ℹ️ T2 · Altın · izci başladı", "Şu an bekleyen emir yok")
                durum_kaydet(durum)
        except Exception as e:
            print("T2 izci hatası:", type(e).__name__, e)
        time.sleep(aralik)


UZAK = "https://raw.githubusercontent.com/cepatolye/t2-izci/main/izci/bildirimler.json"
GORULEN = os.path.expanduser("~/t2_gorulen.json")


def uzak_dongu(bildir_fn, aralik=120):
    """Telefon modu: Dukascopy Türkiye'den engelli. Hesabı GitHub Actions yapar (izci.yml),
    telefon sadece bildirim listesini okur ve yenileri bildirir."""
    try:
        gorulen = set(json.load(open(GORULEN)))
        ilk = False
    except Exception:
        gorulen, ilk = set(), True
    hata_yazildi = False
    while True:
        try:
            req = urllib.request.Request(UZAK + "?t=%d" % time.time(), headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=30) as r:
                liste = json.loads(r.read().decode())
            yeni = [x for x in liste if x["id"] not in gorulen]
            if ilk and yeni:
                yeni = yeni[-1:]  # ilk açılışta sadece güncel durumu bildir
            for x in yeni:
                bildir_fn(x["b"], x["i"])
            gorulen |= {x["id"] for x in liste}
            with open(GORULEN, "w") as f:
                json.dump(sorted(gorulen)[-300:], f)
            if ilk:
                print("T2 uzak izci bağlandı · liste:", len(liste), flush=True)
            ilk, hata_yazildi = False, False
        except Exception as e:
            if not hata_yazildi:
                print("T2 uzak okuma hatası:", type(e).__name__, e, flush=True)
                hata_yazildi = True
        time.sleep(aralik)


def baslat(bildir_fn):
    threading.Thread(target=uzak_dongu, args=(bildir_fn,), daemon=True).start()


if __name__ == "__main__":
    simdi = dt.datetime.now(UTC)
    seri, gunluk = saatlik_seri(simdi)
    if not seri:
        print("Veri alınamadı (Dukascopy). İnternet bağlantısını kontrol et.")
    else:
        d = adim({"ok": {"1": True, "-1": True}}, seri, gunluk, lambda a, b: print(" ", a, "|", b))
        print("Son mum:", dt.datetime.fromtimestamp(seri[-1][0], UTC), "· bekleyen:", d.get("bek"), "· pozisyon:", d.get("poz"))
