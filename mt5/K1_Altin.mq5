//+------------------------------------------------------------------+
//| K1_Altin.mq5 — Tahtacı K1: G2'nin iki kapılı hali                 |
//| Kapı A = 00:00 UTC (TR 03:00), Kapı L = Londra 08:00 yerel saat   |
//| 20 günlük momentum yönünde ATR kırılımı, geceye taşır             |
//| Mühür 12'de geçti: k=0,4 · s=0,7 · kapılar A+L                    |
//| Yalnız DEMO hesapta işlem açar. Gerçek hesapta sadece bildirim.   |
//+------------------------------------------------------------------+
#property copyright "cepatolye"
#property version   "1.00"

#include <Trade/Trade.mqh>

input double Lot           = 0.01;   // lot (her işlem)
input double K_Giris       = 0.4;    // giriş: kapı fiyatı ± K x ATR(gün)
input double S_Stop        = 0.7;    // stop: S x ATR(gün)
input int    Momentum_Gun  = 20;     // yön: dünkü kapanış vs 20 gün önce
input int    ATR_Gun       = 14;     // ATR: son 14 günün TR basit ortalaması
input int    Max_Pozisyon  = 2;      // aynı anda en fazla açık pozisyon
input int    Max_Saat      = 120;    // en uzun tutma (saat)
input double BE_Ek         = 0.5;    // başabaş: giriş + 0,5 $
input double Sigorta_Yuzde = 20.0;   // varlık gün başına göre bu kadar düşerse dur
input long   Sihirli       = 20261212;
input bool   Bildirim      = true;

CTrade trade;
string GV_DUR, GV_GUNBAS, GV_GUN, GV_A, GV_L;

void Bildir(string m) { Print(m); if(Bildirim) SendNotification("K1 · " + _Symbol + " · " + m); }
bool DemoMu() { return (ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO; }
long UtcFark() { return (long)(TimeTradeServer() - TimeGMT()); }
void TrSaat(MqlDateTime &tr) { TimeToStruct(TimeGMT() + 3 * 3600, tr); }

//--- yaz saati yardımcıları (UTC)
datetime Tarih(int y, int m, int d, int h = 0, int mi = 0)
  {
   MqlDateTime s; ZeroMemory(s); s.year = y; s.mon = m; s.day = d; s.hour = h; s.min = mi;
   return StructToTime(s);
  }
int HaftaGunu(datetime t) { MqlDateTime s; TimeToStruct(t, s); return s.day_of_week; }
datetime SonPazar(int y, int m)                 // ayın son pazarı 00:00
  {
   int gun = (m == 2) ? 28 : ((m == 4 || m == 6 || m == 9 || m == 11) ? 30 : 31);
   datetime t = Tarih(y, m, gun);
   return t - HaftaGunu(t) * 86400;
  }
datetime NPazar(int y, int m, int n)            // ayın n. pazarı 00:00
  {
   datetime t = Tarih(y, m, 1);
   int w = HaftaGunu(t);
   return t + ((7 - w) % 7) * 86400 + (n - 1) * 7 * 86400;
  }
// Londra 08:00 yerel saatin UTC karşılığı (verilen UTC gününde)
datetime KapiL(datetime gun0)
  {
   MqlDateTime s; TimeToStruct(gun0, s);
   datetime bas = SonPazar(s.year, 3) + 3600, son = SonPazar(s.year, 10) + 3600;   // BST: 01:00 UTC geçişleri
   bool yaz = (gun0 + 7 * 3600 >= bas && gun0 + 7 * 3600 < son);
   return gun0 + (yaz ? 7 : 8) * 3600;
  }
// New York 08:20 yerel saatin UTC karşılığı (L emrinin son anı)
datetime KapiN(datetime gun0)
  {
   MqlDateTime s; TimeToStruct(gun0, s);
   datetime bas = NPazar(s.year, 3, 2) + 7 * 3600, son = NPazar(s.year, 11, 1) + 6 * 3600;  // EDT geçişleri
   datetime yazli = gun0 + 12 * 3600 + 20 * 60;
   bool yaz = (yazli >= bas && yazli < son);
   return yaz ? yazli : yazli + 3600;
  }

//--- tamamlanmış UTC günleri (bid, H1 mumlarından): en yeni gün indeks 0
int Gunler(double &o[], double &h[], double &l[], double &c[])
  {
   int n = 24 * 60;
   MqlRates r[]; ArraySetAsSeries(r, true);
   int k = CopyRates(_Symbol, PERIOD_H1, 0, n, r);
   if(k < 24 * 30) return 0;
   long fark = UtcFark(), bugun = (long)(TimeGMT() / 86400), onceki = -1;
   ArrayResize(o, 0); ArrayResize(h, 0); ArrayResize(l, 0); ArrayResize(c, 0);
   int s = -1;
   for(int i = 0; i < k; i++)          // yeniden eskiye
     {
      long g = ((long)r[i].time - fark) / 86400;
      if(g >= bugun) continue;
      if(g != onceki)
        {
         s++; ArrayResize(o, s + 1); ArrayResize(h, s + 1); ArrayResize(l, s + 1); ArrayResize(c, s + 1);
         c[s] = r[i].close; h[s] = r[i].high; l[s] = r[i].low; o[s] = r[i].open; onceki = g;
        }
      else
        {
         h[s] = MathMax(h[s], r[i].high); l[s] = MathMin(l[s], r[i].low); o[s] = r[i].open;
        }
     }
   return s + 1;
  }

int Pozisyonlar(ulong &b[])
  {
   ArrayResize(b, 0);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(PositionSelectByTicket(t) && PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == Sihirli)
        { int n = ArraySize(b); ArrayResize(b, n + 1); b[n] = t; }
     }
   return ArraySize(b);
  }
int EmirSayisi()
  {
   int say = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong b = OrderGetTicket(i);
      if(OrderSelect(b) && OrderGetString(ORDER_SYMBOL) == _Symbol && OrderGetInteger(ORDER_MAGIC) == Sihirli) say++;
     }
   return say;
  }
int EmirleriSil()
  {
   int say = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong b = OrderGetTicket(i);
      if(OrderSelect(b) && OrderGetString(ORDER_SYMBOL) == _Symbol && OrderGetInteger(ORDER_MAGIC) == Sihirli)
         if(trade.OrderDelete(b)) say++;
     }
   return say;
  }
void HepsiniKapat(string neden)
  {
   ulong b[];
   int n = Pozisyonlar(b);
   for(int i = 0; i < n; i++) trade.PositionClose(b[i]);
   EmirleriSil();
   Bildir("KAPATILDI · " + neden);
  }

int OnInit()
  {
   trade.SetExpertMagicNumber(Sihirli);
   trade.SetDeviationInPoints(50);
   GV_DUR = "K1_dur_" + _Symbol; GV_GUNBAS = "K1_gunbas_" + _Symbol; GV_GUN = "K1_gun_" + _Symbol;
   GV_A = "K1_A_" + _Symbol; GV_L = "K1_L_" + _Symbol;
   if(!GlobalVariableCheck(GV_DUR)) GlobalVariableSet(GV_DUR, 0);
   // bugün geçmiş kapılar kaçırılmış sayılır (geç kurulumda eski fiyattan emir konmaz)
   datetime g0 = (datetime)((TimeGMT() / 86400) * 86400);
   double gun = (double)(TimeGMT() / 86400);
   if(TimeGMT() > g0 + 600) GlobalVariableSet(GV_A, gun);
   if(TimeGMT() > KapiL(g0) + 600) GlobalVariableSet(GV_L, gun);
   Bildir(DemoMu() ? "başladı (demo) · lot " + DoubleToString(Lot, 2) : "GERÇEK hesap: işlem AÇMAZ, sadece sinyal");
   EventSetTimer(20);
   return INIT_SUCCEEDED;
  }
void OnDeinit(const int r) { EventKillTimer(); }

//--- kapıda emir kur
void KapiEmri(string ad)
  {
   ulong b[];
   if(Pozisyonlar(b) >= Max_Pozisyon) { Bildir("Kapı " + ad + " atlandı · " + IntegerToString(Max_Pozisyon) + " pozisyon dolu"); return; }
   double o[], h[], l[], c[];
   int n = Gunler(o, h, l, c);
   if(n < MathMax(ATR_Gun, Momentum_Gun) + 2) { Bildir("veri yetersiz"); return; }
   double top = 0;
   for(int i = 0; i < ATR_Gun; i++)
      top += MathMax(h[i] - l[i], MathMax(MathAbs(h[i] - c[i + 1]), MathAbs(l[i] - c[i + 1])));
   double A = top / ATR_Gun;
   double M = c[0] - c[Momentum_Gun];
   int yon = (M > 0) ? 1 : (M < 0 ? -1 : 0);
   if(yon == 0 || A <= 0) return;

   double P = SymbolInfoDouble(_Symbol, SYMBOL_BID);      // kapı fiyatı
   double seviye = NormalizeDouble(P + yon * K_Giris * A, _Digits);
   double D = S_Stop * A;
   double sl = NormalizeDouble(seviye - yon * D, _Digits);
   string metin = "Kapı " + ad + " · " + (yon == 1 ? "BUY STOP " : "SELL STOP ") + DoubleToString(seviye, _Digits) +
                  " · SL " + DoubleToString(sl, _Digits) + " (~" + DoubleToString(D * Lot * 100, 0) +
                  " $) · TP yok · ATR " + DoubleToString(A, 1);
   if(!DemoMu()) { Bildir("SİNYAL (gerçek hesap, elle koy) · " + metin); return; }
   bool ok = (yon == 1) ? trade.BuyStop(Lot, seviye, _Symbol, sl, 0, ORDER_TIME_GTC, 0, "K1-" + ad)
                        : trade.SellStop(Lot, seviye, _Symbol, sl, 0, ORDER_TIME_GTC, 0, "K1-" + ad);
   Bildir(ok ? "EMİR · " + metin : "EMİR HATASI · " + IntegerToString(trade.ResultRetcode()));
  }

void OnTimer()
  {
   MqlDateTime tr; TrSaat(tr);
   datetime simdi = TimeGMT();
   datetime g0 = (datetime)((simdi / 86400) * 86400);
   double gun = (double)(simdi / 86400);
   datetime tL = KapiL(g0), tN = KapiN(g0);

   // sigorta
   if(GlobalVariableGet(GV_GUN) != gun)
     { GlobalVariableSet(GV_GUN, gun); GlobalVariableSet(GV_GUNBAS, AccountInfoDouble(ACCOUNT_EQUITY)); }
   double bas = GlobalVariableGet(GV_GUNBAS);
   if(GlobalVariableGet(GV_DUR) == 0 && bas > 0 && AccountInfoDouble(ACCOUNT_EQUITY) < bas * (1.0 - Sigorta_Yuzde / 100.0))
     {
      GlobalVariableSet(GV_DUR, 1);
      HepsiniKapat("SİGORTA: varlık %" + DoubleToString(Sigorta_Yuzde, 0) + " düştü, bot durdu");
     }

   ulong b[];
   int np = Pozisyonlar(b);
   // cuma 23:00 TR
   if(tr.day_of_week == 5 && tr.hour >= 23 && (np > 0 || EmirSayisi() > 0)) { HepsiniKapat("Cuma 23:00"); return; }

   // bekleyen emir süresi: A emri L'de, L emri N'de silinir
   if(simdi >= tL && simdi < tL + 600 && EmirleriSil() > 0) Bildir("A emri silindi · Londra kapısına kadar dolmadı");
   if(simdi >= tN && EmirleriSil() > 0) Bildir("L emri silindi · NY açılışına kadar dolmadı");

   // açık pozisyonlar: süre ve başabaş
   for(int i = 0; i < np; i++)
     {
      if(!PositionSelectByTicket(b[i])) continue;
      long tip = PositionGetInteger(POSITION_TYPE);
      double giris = PositionGetDouble(POSITION_PRICE_OPEN), sl = PositionGetDouble(POSITION_SL);
      datetime acilis = (datetime)PositionGetInteger(POSITION_TIME);
      if(TimeTradeServer() - acilis >= Max_Saat * 3600) { trade.PositionClose(b[i]); Bildir("ÇIKIŞ · 120 saat doldu"); continue; }
      if(sl <= 0) continue;
      bool alis = (tip == POSITION_TYPE_BUY);
      double D = alis ? giris - sl : sl - giris;      // stop hâlâ zarar tarafındaysa ilk mesafe
      if(D <= 0) continue;                            // zaten başabaşta
      double fiyat = alis ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double kar = alis ? fiyat - giris : giris - fiyat;
      double be = NormalizeDouble(alis ? giris + BE_Ek : giris - BE_Ek, _Digits);
      if(kar >= D && trade.PositionModify(b[i], be, 0)) Bildir("STOP BAŞABAŞA · " + DoubleToString(be, _Digits));
     }

   if(GlobalVariableGet(GV_DUR) != 0) return;
   if(tr.day_of_week == 0 || tr.day_of_week == 6) return;
   MqlDateTime u; TimeToStruct(simdi, u);
   if(u.day_of_week == 0 || u.day_of_week == 6) return;

   // Kapı A: 00:00 UTC, ilk 10 dakika içinde
   if(GlobalVariableGet(GV_A) != gun && simdi >= g0 && simdi < g0 + 600)
     { GlobalVariableSet(GV_A, gun); KapiEmri("A"); }
   // Kapı L: Londra 08:00, ilk 10 dakika içinde (A emri önce silinir)
   if(GlobalVariableGet(GV_L) != gun && simdi >= tL && simdi < tL + 600)
     { GlobalVariableSet(GV_L, gun); EmirleriSil(); KapiEmri("L"); }
  }

void OnTick() {}

void OnTradeTransaction(const MqlTradeTransaction &tx, const MqlTradeRequest &rq, const MqlTradeResult &rs)
  {
   if(tx.type != TRADE_TRANSACTION_DEAL_ADD || !HistoryDealSelect(tx.deal)) return;
   if(HistoryDealGetInteger(tx.deal, DEAL_MAGIC) != Sihirli) return;
   long giris = HistoryDealGetInteger(tx.deal, DEAL_ENTRY);
   double fiyat = HistoryDealGetDouble(tx.deal, DEAL_PRICE);
   if(giris == DEAL_ENTRY_IN)
      Bildir("GİRİŞ " + (HistoryDealGetInteger(tx.deal, DEAL_TYPE) == DEAL_TYPE_BUY ? "LONG" : "SHORT") + " · " +
             DoubleToString(fiyat, _Digits) + " · " + HistoryDealGetString(tx.deal, DEAL_COMMENT));
   else if(giris == DEAL_ENTRY_OUT)
      Bildir("ÇIKIŞ · " + DoubleToString(fiyat, _Digits) + " · " + DoubleToString(HistoryDealGetDouble(tx.deal, DEAL_PROFIT), 2) + " $");
  }
//+------------------------------------------------------------------+
