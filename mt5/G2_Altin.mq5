//+------------------------------------------------------------------+
//| G2_Altin.mq5 — Tahtacı G2: açılıştan ATR kırılımı,                |
//| 20 günlük momentum yönünde, geceye taşır (Mühür 11'de geçti)      |
//| Yalnız DEMO hesapta işlem açar. Gerçek hesapta sadece bildirim.   |
//+------------------------------------------------------------------+
#property copyright "cepatolye"
#property version   "1.00"

#include <Trade/Trade.mqh>

input double Lot           = 0.01;   // lot
input double K_Giris       = 0.3;    // giriş: açılış ± K x ATR(gün)
input double S_Stop        = 0.5;    // stop: S x ATR(gün)
input int    Momentum_Gun  = 20;     // yön: dünkü kapanış vs 20 gün önce
input int    ATR_Gun       = 14;     // ATR: son 14 günün TR basit ortalaması
input int    Emir_Son_UTC  = 17;     // bekleyen emir bu UTC saatinde silinir (TR 20:00)
input int    Max_Saat      = 120;    // en uzun tutma (saat)
input double BE_Ek         = 0.5;    // başabaş: giriş + 0,5 $
input double Sigorta_Yuzde = 20.0;   // varlık gün başına göre bu kadar düşerse dur
input long   Sihirli       = 20261211;
input bool   Bildirim      = true;

CTrade trade;
long   son_gun = -1;
string GV_DUR, GV_GUNBAS, GV_GUN, GV_BE;

void Bildir(string m) { Print(m); if(Bildirim) SendNotification("G2 · " + _Symbol + " · " + m); }
bool DemoMu() { return (ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO; }
long UtcFark() { return (long)(TimeTradeServer() - TimeGMT()); }
void TrSaat(MqlDateTime &tr) { TimeToStruct(TimeGMT() + 3 * 3600, tr); }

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

bool PozisyonVar(ulong &bilet)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong b = PositionGetTicket(i);
      if(PositionSelectByTicket(b) && PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == Sihirli) { bilet = b; return true; }
     }
   return false;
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
   ulong b;
   while(PozisyonVar(b)) { if(!trade.PositionClose(b)) break; }
   EmirleriSil();
   Bildir("KAPATILDI · " + neden);
  }

int OnInit()
  {
   trade.SetExpertMagicNumber(Sihirli);
   trade.SetDeviationInPoints(50);
   GV_DUR = "G2_dur_" + _Symbol; GV_GUNBAS = "G2_gunbas_" + _Symbol; GV_GUN = "G2_gun_" + _Symbol;
   GV_BE = "G2_be_" + _Symbol;
   if(!GlobalVariableCheck(GV_DUR)) GlobalVariableSet(GV_DUR, 0);
   son_gun = (long)(TimeGMT() / 86400);    // bugünün emri, gün başında kaçırıldıysa konmaz
   Bildir(DemoMu() ? "başladı (demo) · lot " + DoubleToString(Lot, 2) : "GERÇEK hesap: işlem AÇMAZ, sadece sinyal");
   EventSetTimer(20);
   return INIT_SUCCEEDED;
  }
void OnDeinit(const int r) { EventKillTimer(); }

void OnTimer()
  {
   MqlDateTime tr; TrSaat(tr);
   MqlDateTime u; TimeToStruct(TimeGMT(), u);
   // sigorta
   double gun = (double)(TimeGMT() / 86400);
   if(GlobalVariableGet(GV_GUN) != gun)
     { GlobalVariableSet(GV_GUN, gun); GlobalVariableSet(GV_GUNBAS, AccountInfoDouble(ACCOUNT_EQUITY)); }
   double bas = GlobalVariableGet(GV_GUNBAS);
   if(GlobalVariableGet(GV_DUR) == 0 && bas > 0 && AccountInfoDouble(ACCOUNT_EQUITY) < bas * (1.0 - Sigorta_Yuzde / 100.0))
     {
      GlobalVariableSet(GV_DUR, 1);
      HepsiniKapat("SİGORTA: varlık %" + DoubleToString(Sigorta_Yuzde, 0) + " düştü, bot durdu");
     }
   ulong b;
   // cuma 23:00 TR
   if(tr.day_of_week == 5 && tr.hour >= 23 && PozisyonVar(b)) HepsiniKapat("Cuma 23:00");
   // bekleyen emir süresi
   if(u.hour >= Emir_Son_UTC && EmirleriSil() > 0) Bildir("EMİR SİLİNDİ · gün içinde dolmadı");

   // açık pozisyon: süre ve başabaş
   if(PozisyonVar(b))
     {
      long tip = PositionGetInteger(POSITION_TYPE);
      double giris = PositionGetDouble(POSITION_PRICE_OPEN), sl = PositionGetDouble(POSITION_SL);
      datetime acilis = (datetime)PositionGetInteger(POSITION_TIME);
      if(TimeTradeServer() - acilis >= Max_Saat * 3600) { trade.PositionClose(b); Bildir("ÇIKIŞ · 120 saat doldu"); return; }
      double D = GlobalVariableGet(GV_BE);    // stop mesafesi (giriş anında kaydedildi)
      if(D > 0)
        {
         double fiyat = (tip == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double kar = (tip == POSITION_TYPE_BUY) ? fiyat - giris : giris - fiyat;
         double be = NormalizeDouble((tip == POSITION_TYPE_BUY) ? giris + BE_Ek : giris - BE_Ek, _Digits);
         bool gerek = (tip == POSITION_TYPE_BUY) ? (sl < be) : (sl > be || sl == 0);
         if(kar >= D && gerek && trade.PositionModify(b, be, 0))
           { GlobalVariableSet(GV_BE, 0); Bildir("STOP BAŞABAŞA · " + DoubleToString(be, _Digits)); }
        }
      return;
     }

   // yeni UTC günü: emir kur
   long bugun = (long)(TimeGMT() / 86400);
   if(bugun == son_gun || u.hour >= Emir_Son_UTC) return;
   son_gun = bugun;
   if(GlobalVariableGet(GV_DUR) != 0) return;
   if(tr.day_of_week == 0 || tr.day_of_week == 6) return;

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

   double O = SymbolInfoDouble(_Symbol, SYMBOL_BID);     // günün açılışı (ilk tik)
   double seviye = NormalizeDouble(O + yon * K_Giris * A, _Digits);
   double D = S_Stop * A;
   double sl = NormalizeDouble(seviye - yon * D, _Digits);
   GlobalVariableSet(GV_BE, D);
   string metin = (yon == 1 ? "BUY STOP " : "SELL STOP ") + DoubleToString(seviye, _Digits) + " · SL " +
                  DoubleToString(sl, _Digits) + " (~" + DoubleToString(D * Lot * 100, 0) + " $) · TP yok · ATR " +
                  DoubleToString(A, 1);
   if(!DemoMu()) { Bildir("SİNYAL (gerçek hesap, elle koy) · " + metin); return; }
   bool ok = (yon == 1) ? trade.BuyStop(Lot, seviye, _Symbol, sl, 0, ORDER_TIME_GTC, 0, "G2")
                        : trade.SellStop(Lot, seviye, _Symbol, sl, 0, ORDER_TIME_GTC, 0, "G2");
   Bildir(ok ? "EMİR · " + metin : "EMİR HATASI · " + IntegerToString(trade.ResultRetcode()));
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
             DoubleToString(fiyat, _Digits));
   else if(giris == DEAL_ENTRY_OUT)
      Bildir("ÇIKIŞ · " + DoubleToString(fiyat, _Digits) + " · " + DoubleToString(HistoryDealGetDouble(tx.deal, DEAL_PROFIT), 2) + " $");
  }
//+------------------------------------------------------------------+
