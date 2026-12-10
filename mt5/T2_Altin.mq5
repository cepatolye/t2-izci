//+------------------------------------------------------------------+
//| T2_Altin.mq5 — Tahtacı T2: 1s Donchian(96) kırılımı               |
//| + günlük 20 gün momentum filtresi (Mühür 2'de geçen strateji)     |
//| Yalnız DEMO hesapta işlem açar. Gerçek hesapta sadece bildirim.   |
//+------------------------------------------------------------------+
#property copyright "cepatolye"
#property version   "1.00"

#include <Trade/Trade.mqh>

//--- ayarlar
input double Lot            = 0.01;   // lot
input int    N_Kanal        = 96;     // giriş kanalı (1s mum)
input int    M_Takip        = 12;     // trailing / tekrar giriş kanalı
input double K_ATR          = 2.0;    // stop = K x ATR14(1s)
input double D_Alt          = 10.0;   // stop en az ($)
input double D_Ust          = 60.0;   // stop bundan büyükse işlem yok ($)
input int    Max_Saat       = 120;    // en uzun tutma (saat)
input int    Gun_Momentum   = 20;     // günlük filtre: kapanış > 20 gün önceki
input double Sigorta_Yuzde  = 20.0;   // varlık gün başına göre bu kadar düşerse dur
input long   Sihirli        = 20261210;
input bool   Bildirim       = true;   // telefona MT5 bildirimi

CTrade trade;
datetime son_bar = 0;
string GV_OKL, GV_OKS, GV_DUR, GV_GUNBAS, GV_GUN;

//+------------------------------------------------------------------+
void Bildir(string m)
  {
   Print(m);
   if(Bildirim) SendNotification("T2 · " + _Symbol + " · " + m);
  }

bool DemoMu()
  {
   return (ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO;
  }

// sunucu saati -> UTC farkı (saniye)
long UtcFark() { return (long)(TimeTradeServer() - TimeGMT()); }

// TR saati (UTC+3) bileşenleri
void TrSaat(MqlDateTime &tr)
  {
   TimeToStruct(TimeGMT() + 3 * 3600, tr);
  }

//--- Wilder ATR14, kapanmış 1s mumlardan (shift 1 = son kapanan)
double AtrWilder()
  {
   int n = 300;
   double h[], l[], c[];
   ArraySetAsSeries(h, true); ArraySetAsSeries(l, true); ArraySetAsSeries(c, true);
   if(CopyHigh(_Symbol, PERIOD_H1, 1, n + 1, h) < n + 1) return 0;
   if(CopyLow(_Symbol, PERIOD_H1, 1, n + 1, l) < n + 1) return 0;
   if(CopyClose(_Symbol, PERIOD_H1, 1, n + 1, c) < n + 1) return 0;
   // eskiden yeniye
   double a = 0; int say = 0;
   for(int i = n - 1; i >= 0; i--)
     {
      double tr = MathMax(h[i] - l[i], MathMax(MathAbs(h[i] - c[i + 1]), MathAbs(l[i] - c[i + 1])));
      say++;
      if(say <= 14) { a += tr; if(say == 14) a /= 14.0; }
      else a += (tr - a) / 14.0;
     }
   return a;
  }

//--- günlük (UTC) yön: son kapanmış UTC gününün kapanışı vs 20 gün öncesi
int GunlukYon()
  {
   int n = 24 * 40;
   double c[]; datetime t[];
   ArraySetAsSeries(c, true); ArraySetAsSeries(t, true);
   int k = CopyClose(_Symbol, PERIOD_H1, 1, n, c);
   if(k < 24 * 25 || CopyTime(_Symbol, PERIOD_H1, 1, k, t) < k) return 0;
   long fark = UtcFark();
   long bugun = (long)(TimeGMT() / 86400);
   double kap[]; ArrayResize(kap, 0);
   long onceki_gun = -1;
   // yeniden eskiye: her UTC gününün ilk görülen (en yeni) mumu o günün kapanışı
   for(int i = 0; i < k; i++)
     {
      long g = ((long)t[i] - fark) / 86400;
      if(g >= bugun) continue;            // bugün kapanmadı
      if(g != onceki_gun)
        {
         int s = ArraySize(kap); ArrayResize(kap, s + 1); kap[s] = c[i];
         onceki_gun = g;
        }
     }
   if(ArraySize(kap) <= Gun_Momentum) return 0;
   if(kap[0] > kap[Gun_Momentum]) return 1;
   if(kap[0] < kap[Gun_Momentum]) return -1;
   return 0;
  }

double EnYuksek(int bas, int adet)
  {
   double h[]; ArraySetAsSeries(h, true);
   if(CopyHigh(_Symbol, PERIOD_H1, bas, adet, h) < adet) return 0;
   return h[ArrayMaximum(h)];
  }
double EnDusuk(int bas, int adet)
  {
   double l[]; ArraySetAsSeries(l, true);
   if(CopyLow(_Symbol, PERIOD_H1, bas, adet, l) < adet) return 0;
   return l[ArrayMinimum(l)];
  }

//--- açık pozisyon / bekleyen emir bulucular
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
void EmirleriSil()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong b = OrderGetTicket(i);
      if(OrderSelect(b) && OrderGetString(ORDER_SYMBOL) == _Symbol && OrderGetInteger(ORDER_MAGIC) == Sihirli)
         trade.OrderDelete(b);
     }
  }
bool EmirBul(ulong &bilet, int &yon, double &seviye)
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong b = OrderGetTicket(i);
      if(OrderSelect(b) && OrderGetString(ORDER_SYMBOL) == _Symbol && OrderGetInteger(ORDER_MAGIC) == Sihirli)
        {
         bilet = b;
         yon = (OrderGetInteger(ORDER_TYPE) == ORDER_TYPE_BUY_STOP) ? 1 : -1;
         seviye = OrderGetDouble(ORDER_PRICE_OPEN);
         return true;
        }
     }
   return false;
  }

void HepsiniKapat(string neden)
  {
   ulong b;
   while(PozisyonVar(b)) { if(!trade.PositionClose(b)) break; }
   EmirleriSil();
   Bildir("KAPATILDI · " + neden);
  }

//+------------------------------------------------------------------+
int OnInit()
  {
   trade.SetExpertMagicNumber(Sihirli);
   trade.SetDeviationInPoints(50);
   GV_OKL = "T2_okL_" + _Symbol; GV_OKS = "T2_okS_" + _Symbol; GV_DUR = "T2_dur_" + _Symbol;
   GV_GUNBAS = "T2_gunbas_" + _Symbol; GV_GUN = "T2_gun_" + _Symbol;
   if(!GlobalVariableCheck(GV_OKL)) GlobalVariableSet(GV_OKL, 1);
   if(!GlobalVariableCheck(GV_OKS)) GlobalVariableSet(GV_OKS, 1);
   if(!GlobalVariableCheck(GV_DUR)) GlobalVariableSet(GV_DUR, 0);
   if(!DemoMu())
      Bildir("GERÇEK hesap: bot işlem AÇMAZ, sadece sinyal bildirir.");
   else
      Bildir("başladı (demo) · lot " + DoubleToString(Lot, 2));
   EventSetTimer(30);
   return INIT_SUCCEEDED;
  }
void OnDeinit(const int r) { EventKillTimer(); }

//--- sigorta + cuma kapanışı + rollover: her 30 sn
void OnTimer()
  {
   MqlDateTime tr; TrSaat(tr);
   // gün başı varlık
   double gun = (double)(TimeGMT() / 86400);
   if(GlobalVariableGet(GV_GUN) != gun)
     {
      GlobalVariableSet(GV_GUN, gun);
      GlobalVariableSet(GV_GUNBAS, AccountInfoDouble(ACCOUNT_EQUITY));
     }
   double bas = GlobalVariableGet(GV_GUNBAS);
   if(GlobalVariableGet(GV_DUR) == 0 && bas > 0 &&
      AccountInfoDouble(ACCOUNT_EQUITY) < bas * (1.0 - Sigorta_Yuzde / 100.0))
     {
      GlobalVariableSet(GV_DUR, 1);
      HepsiniKapat("SİGORTA: varlık gün başına göre %" + DoubleToString(Sigorta_Yuzde, 0) +
                   " düştü. Bot durdu; yeniden başlatmak için EA'yı kaldırıp tekrar ekle.");
     }
   // cuma 23:00 TR: hafta sonuna taşıma
   ulong b;
   if(tr.day_of_week == 5 && tr.hour >= 23 && (PozisyonVar(b) || OrdersTotal() > 0))
      HepsiniKapat("Cuma 23:00");
   // rollover 00:30-02:00 TR: bekleyen emir yok
   int dk = tr.hour * 60 + tr.min;
   if(dk >= 30 && dk < 120) EmirleriSil();
  }

//--- her yeni 1s mumda karar
void OnTick()
  {
   datetime t0 = iTime(_Symbol, PERIOD_H1, 0);
   if(t0 == son_bar) return;
   son_bar = t0;
   if(GlobalVariableGet(GV_DUR) != 0) return;

   MqlDateTime tr; TrSaat(tr);
   int dk = tr.hour * 60 + tr.min;
   bool yasak = (tr.day_of_week == 0 || tr.day_of_week == 6) || (dk >= 30 && dk < 120) ||
                (tr.day_of_week == 5 && tr.hour >= 22);
   bool demo = DemoMu();
   double c1 = iClose(_Symbol, PERIOD_H1, 1);

   // 1) açık pozisyon: süre ve trailing
   ulong bilet;
   if(PozisyonVar(bilet))
     {
      long tip = PositionGetInteger(POSITION_TYPE);
      datetime acilis = (datetime)PositionGetInteger(POSITION_TIME);
      double sl = PositionGetDouble(POSITION_SL);
      if((TimeTradeServer() - acilis) >= Max_Saat * 3600)
        {
         trade.PositionClose(bilet);
         Bildir("ÇIKIŞ · 120 saat doldu");
         GlobalVariableSet(tip == POSITION_TYPE_BUY ? GV_OKL : GV_OKS, 0);
        }
      else
        {
         double yeni = (tip == POSITION_TYPE_BUY) ? MathMax(sl, EnDusuk(1, M_Takip))
                                                   : MathMin(sl, EnYuksek(1, M_Takip));
         yeni = NormalizeDouble(yeni, _Digits);
         if(MathAbs(yeni - sl) >= 0.5)
           {
            if(trade.PositionModify(bilet, yeni, 0))
               Bildir("STOP ÇEKİLDİ · " + DoubleToString(yeni, _Digits));
           }
        }
      return;
     }

   // pozisyon yoksa: önceki pozisyon kapandıysa tekrar giriş izni
   //   long: son kapanış < önceki 12 mumun tepesi ; short: > önceki 12 mumun dibi
   if(GlobalVariableGet(GV_OKL) == 0 && c1 < EnYuksek(2, M_Takip)) GlobalVariableSet(GV_OKL, 1);
   if(GlobalVariableGet(GV_OKS) == 0 && c1 > EnDusuk(2, M_Takip)) GlobalVariableSet(GV_OKS, 1);

   // 2) bekleyen emir kur / güncelle
   int yon = GunlukYon();
   bool izin = (yon == 1 && GlobalVariableGet(GV_OKL) == 1) || (yon == -1 && GlobalVariableGet(GV_OKS) == 1);
   double atr = AtrWilder();
   double D = K_ATR * atr;
   ulong eb; int ey; double es;
   bool emir_var = EmirBul(eb, ey, es);

   if(yasak || yon == 0 || !izin || atr <= 0 || D > D_Ust)
     {
      if(emir_var) { trade.OrderDelete(eb); Bildir("EMRİ SİL · koşul bozuldu"); }
      return;
     }
   D = MathMax(D, D_Alt);
   double seviye = NormalizeDouble(yon == 1 ? EnYuksek(1, N_Kanal) : EnDusuk(1, N_Kanal), _Digits);
   double sl = NormalizeDouble(seviye - yon * D, _Digits);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double min_mesafe = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   bool gecerli = (yon == 1) ? (seviye > ask + min_mesafe) : (seviye < bid - min_mesafe);
   string tur = (yon == 1) ? "BUY STOP" : "SELL STOP";
   string metin = tur + " " + DoubleToString(seviye, _Digits) + " · SL " + DoubleToString(sl, _Digits) +
                  " (~" + DoubleToString(D * Lot * 100, 0) + " $) · TP yok";

   if(emir_var && (ey != yon || MathAbs(es - seviye) >= _Point))
     {
      trade.OrderDelete(eb); emir_var = false;
     }
   if(emir_var || !gecerli) return;

   if(!demo) { Bildir("SİNYAL (gerçek hesap, elle koy) · " + metin); return; }
   bool ok = (yon == 1) ? trade.BuyStop(Lot, seviye, _Symbol, sl, 0, ORDER_TIME_GTC, 0, "T2")
                        : trade.SellStop(Lot, seviye, _Symbol, sl, 0, ORDER_TIME_GTC, 0, "T2");
   if(ok) Bildir("EMİR · " + metin);
   else   Bildir("EMİR HATASI · " + IntegerToString(trade.ResultRetcode()));
  }

//--- dolum ve kapanış bildirimi, tekrar giriş kilidi
void OnTradeTransaction(const MqlTradeTransaction &tx, const MqlTradeRequest &rq, const MqlTradeResult &rs)
  {
   if(tx.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(!HistoryDealSelect(tx.deal)) return;
   if(HistoryDealGetInteger(tx.deal, DEAL_MAGIC) != Sihirli) return;
   long giris = HistoryDealGetInteger(tx.deal, DEAL_ENTRY);
   long tip = HistoryDealGetInteger(tx.deal, DEAL_TYPE);
   double fiyat = HistoryDealGetDouble(tx.deal, DEAL_PRICE);
   if(giris == DEAL_ENTRY_IN)
      Bildir("GİRİŞ " + (tip == DEAL_TYPE_BUY ? "LONG" : "SHORT") + " · " + DoubleToString(fiyat, _Digits));
   else if(giris == DEAL_ENTRY_OUT)
     {
      double kar = HistoryDealGetDouble(tx.deal, DEAL_PROFIT);
      // kapanan pozisyon long ise çıkış işlemi SELL'dir
      GlobalVariableSet(tip == DEAL_TYPE_SELL ? GV_OKL : GV_OKS, 0);
      Bildir("ÇIKIŞ · " + DoubleToString(fiyat, _Digits) + " · " + DoubleToString(kar, 2) + " $");
     }
  }
//+------------------------------------------------------------------+
