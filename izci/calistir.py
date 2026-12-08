#!/usr/bin/env python3
"""GitHub Actions'ta T2 izciyi tek adım çalıştırır; bildirimleri izci/bildirimler.json'a yazar.
Telefon (t2izci.py, uzak mod) bu dosyayı raw.githubusercontent üzerinden okuyup bildirim atar."""
import datetime as dt, json, os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import t2izci as T

KOK = os.path.dirname(os.path.abspath(__file__))
T.DURUM = os.path.join(KOK, "durum.json")
T.ONBELLEK = os.path.join(KOK, "..", ".t2_onbellek")
BILDIRIM = os.path.join(KOK, "bildirimler.json")

liste = json.load(open(BILDIRIM)) if os.path.exists(BILDIRIM) else []
yeni = []
def ekle(b, i):
    yeni.append({"id": "%d-%d" % (int(time.time()), len(liste) + len(yeni)), "t": int(time.time()), "b": b, "i": i})

def tohumla():
    """Depodaki veri/*.csv.gz dakikalarından gün önbelleğini doldurur (Dukascopy 503 yükünü azaltır)."""
    import csv, glob, gzip
    os.makedirs(T.ONBELLEK, exist_ok=True)
    son = dt.date.today() - dt.timedelta(days=40)
    for f in sorted(glob.glob(os.path.join(KOK, "..", "veri", "XAUUSD_M1_*.csv.gz")))[-2:]:
        gunler = {}
        for r in csv.DictReader(gzip.open(f, "rt")):
            if float(r["v"]) <= 0:
                continue
            t = int(r["t"]); g = dt.datetime.fromtimestamp(t, T.UTC).date()
            if g < son:
                continue
            m = [round((float(r[a]) + float(r[b])) / 2, 3) for a, b in (("bo", "ao"), ("bh", "ah"), ("bl", "al"), ("bc", "ac"))]
            gunler.setdefault(g, []).append([t] + m)
        bugun = dt.datetime.now(T.UTC).date()
        for g, satir in gunler.items():
            yol = os.path.join(T.ONBELLEK, g.isoformat() + ".json")
            if g < bugun - dt.timedelta(days=1) and not os.path.exists(yol):
                json.dump(sorted(satir), open(yol, "w"))

tohumla()
durum = T.durum_yukle()
ilk = "son_t" not in durum
seri, gunluk = T.saatlik_seri(dt.datetime.now(T.UTC))
if not seri:
    print("veri yok"); sys.exit(0)
durum = T.adim(durum, seri, gunluk, (lambda a, b: None) if ilk else ekle)
if ilk:
    p, bk = durum.get("poz"), durum.get("bek")
    if p:
        ekle("ℹ️ T2 · Altın · AÇIK POZİSYON (sanal)",
             "%s ~%.2f · güncel stop %.2f" % ("LONG" if p["d"] == 1 else "SHORT", p["giris"], p["stop"]))
    elif bk:
        tur = "BUY STOP" if bk["d"] == 1 else "SELL STOP"
        ekle("📌 T2 · Altın · %s %.2f" % (tur, bk["lv"]),
             "Emri koy: %s %.2f · SL %.2f (~%.0f $/0,01 lot) · TP yok" % (tur, bk["lv"], bk["lv"] - bk["d"] * bk["D"], bk["D"]))
    else:
        ekle("ℹ️ T2 · Altın · izci başladı", "Şu an bekleyen emir yok")
T.durum_kaydet(durum)
liste = (liste + yeni)[-60:]
json.dump(liste, open(BILDIRIM, "w"), ensure_ascii=False, indent=0)
print("son mum:", dt.datetime.fromtimestamp(seri[-1][0], T.UTC), "| yeni bildirim:", len(yeni))
for x in yeni: print(" ", x["b"], "|", x["i"])
