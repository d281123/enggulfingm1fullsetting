//+------------------------------------------------------------------+
//| EA: Aggressive Engulfing M1 - Clean Final                        |
//| Features: MultiPos, MultiPending, OCO, SL+ sekali geser          |
//+------------------------------------------------------------------+
#property strict
#include <Trade\Trade.mqh>
CTrade trade;

//---------------- INPUTS ----------------
input double LotSize               = 0.01;
input int    EMA_Period            = 20;
input int    ExpireMinutes         = 20;
input long   MagicNumber           = 123456;
input bool   UseEMAFilter          = false;
input bool   AllowMultiPending      = true;  // Izinkan beberapa pending order
input bool   AllowMultiplePositions = true;  // Izinkan beberapa posisi berjalan
input bool   UseOCO                 = true;  // Hapus pending jika ada posisi terbuka (OCO)
input bool   UseSLPlus              = true;  // SL+ geser sekali saat profit 1×SL


//---------------- GLOBALS ----------------
double  ema_buf[];
MqlRates rates[];
int     ema_handle = INVALID_HANDLE;
datetime lastSignal = 0;

//==================================================================
// Helper: safe OrderSend wrapper
//==================================================================
bool SafeOrderSend(MqlTradeRequest &req, MqlTradeResult &res)
{
   ZeroMemory(res);
   bool ok = OrderSend(req,res);
   if(!ok)
   {
      PrintFormat("OrderSend FAILED action=%d symbol=%s type=%d price=%.5f ret=%d GetLastError=%d",
                  req.action, req.symbol, req.type, req.price, (int)res.retcode, GetLastError());
      return false;
   }
   else
   {
      PrintFormat("OrderSend OK action=%d symbol=%s type=%d price=%.5f order=%I64u ret=%d",
                  req.action, req.symbol, req.type, req.price, res.order, (int)res.retcode);
      return true;
   }
}

//==================================================================
// INIT
//==================================================================
int OnInit()
{
   ArraySetAsSeries(ema_buf,true);
   ArraySetAsSeries(rates,true);

   ema_handle = iMA(_Symbol,PERIOD_M1,EMA_Period,0,MODE_EMA,PRICE_CLOSE);
   if(ema_handle == INVALID_HANDLE)
   {
      Print("EMA handle error");
      return INIT_FAILED;
   }

   Print("EA Aggressive Engulfing M1 FINAL (SL+ sekali geser) loaded.");
   return INIT_SUCCEEDED;
}

//==================================================================
// Count EA positions by type
//==================================================================
int CountEATypePositions(ENUM_POSITION_TYPE posType)
{
   int count = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(!PositionSelectByTicket(t)) continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      if((int)PositionGetInteger(POSITION_TYPE) == (int)posType) count++;
   }
   return count;
}

//==================================================================
// DELETE EXPIRED ORDERS
//==================================================================
void DeleteExpiredPendings()
{
   datetime now = TimeCurrent();
   int total = OrdersTotal();

   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0) continue;
      if(!OrderSelect(ticket)) continue;

      long type = OrderGetInteger(ORDER_TYPE);
      if(type != ORDER_TYPE_BUY_LIMIT && type != ORDER_TYPE_SELL_LIMIT) continue;

      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC)  != MagicNumber) continue;

      datetime exp = (datetime)OrderGetInteger(ORDER_TIME_EXPIRATION);
      if(exp != 0 && now > exp)
      {
         MqlTradeRequest req; MqlTradeResult res;
         ZeroMemory(req); ZeroMemory(res);
         req.action = TRADE_ACTION_REMOVE;
         req.order  = ticket;
         SafeOrderSend(req,res);
      }
   }
}

//==================================================================
// DELETE ALL PENDINGS (by EA magic & symbol)
//==================================================================
void DeleteAllPendings()
{
   int total = OrdersTotal();
   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0) continue;
      if(!OrderSelect(ticket)) continue;

      long type = OrderGetInteger(ORDER_TYPE);
      if(type != ORDER_TYPE_BUY_LIMIT && type != ORDER_TYPE_SELL_LIMIT) continue;

      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC)  != MagicNumber) continue;

      MqlTradeRequest req; MqlTradeResult res;
      ZeroMemory(req); ZeroMemory(res);
      req.action = TRADE_ACTION_REMOVE;
      req.order  = ticket;
      SafeOrderSend(req,res);
   }
}

//==================================================================
// PLACE PENDING ORDER
//==================================================================
ulong PlacePending(bool isBuy,double entry,double sl,double tp)
{
   MqlTradeRequest req; MqlTradeResult res;
   ZeroMemory(req); ZeroMemory(res);

   req.action        = TRADE_ACTION_PENDING;
   req.symbol        = _Symbol;
   req.magic         = MagicNumber;
   req.volume        = LotSize;
   req.type          = isBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
   req.price         = entry;
   req.sl            = sl;
   req.tp            = tp;

   if(ExpireMinutes > 0)
   {
      req.type_time  = ORDER_TIME_SPECIFIED;
      req.expiration = TimeCurrent() + ExpireMinutes * 60;
   }
   else
   {
      req.type_time  = ORDER_TIME_GTC;
      req.expiration = 0;
   }

   req.type_filling  = ORDER_FILLING_RETURN;

   if(SafeOrderSend(req,res))
      return res.order;

   return 0;
}

//==================================================================
// SL+ SEKALI GESER
//==================================================================
void ManageSLPlusOnce()
{
   if(!UseSLPlus) return;

   int posTotal = PositionsTotal();
   if(posTotal == 0) return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   for(int i = posTotal - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;

      int type      = (int)PositionGetInteger(POSITION_TYPE);
      double entry  = PositionGetDouble(POSITION_PRICE_OPEN);
      double slOld  = PositionGetDouble(POSITION_SL);
      double tp     = PositionGetDouble(POSITION_TP);

      if(slOld <= 0) continue;

      double slDist = MathAbs(entry - slOld);
      if(slDist < Point()*2) continue;

      double profitDist = (type == POSITION_TYPE_BUY ? bid - entry : entry - ask);

      // hanya sekali geser SL+
      bool slPlusSet = (type == POSITION_TYPE_BUY ? slOld > entry : slOld < entry);
      if(profitDist >= slDist && !slPlusSet)
      {
         double newSL;
         if(type == POSITION_TYPE_BUY)
            newSL = entry + 0.5 * slDist;
         else
            newSL = entry - 0.5 * slDist;

         trade.PositionModify(_Symbol,newSL,tp);
      }
   }
}

//==================================================================
// CHECK ACTIVE PENDING / POSITION
//==================================================================
bool HasActivePendingOrPosition()
{
   int pTotal = PositionsTotal();
   for(int i = 0; i < pTotal; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;

      if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
         PositionGetInteger(POSITION_MAGIC)==MagicNumber)
         return true;
   }

   int oTotal = OrdersTotal();
   for(int i = 0; i < oTotal; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0) continue;
      if(!OrderSelect(ticket)) continue;

      long type = OrderGetInteger(ORDER_TYPE);
      if(type!=ORDER_TYPE_BUY_LIMIT && type!=ORDER_TYPE_SELL_LIMIT) continue;

      if(OrderGetString(ORDER_SYMBOL)==_Symbol &&
         OrderGetInteger(ORDER_MAGIC)==MagicNumber)
         return true;
   }

   return false;
}

//==================================================================
// ONTICK LOGIC
//==================================================================
void OnTick()
{
   DeleteExpiredPendings();
   ManageSLPlusOnce();

   if(UseOCO)
   {
      int posTotal = PositionsTotal();
      bool hasEApos = false;
      for(int i = 0; i < posTotal; i++)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if(!PositionSelectByTicket(t)) continue;
         if(PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == MagicNumber)
         {
            hasEApos = true;
            break;
         }
      }
      if(hasEApos)
         DeleteAllPendings();
   }

   if(!AllowMultiplePositions && HasActivePendingOrPosition()) return;

   if(CopyRates(_Symbol,PERIOD_M1,0,5,rates) < 3) return;
   if(CopyBuffer(ema_handle,0,0,3,ema_buf) <= 0) return;

   double emaNow = ema_buf[0];

   double r1_open = rates[1].open, r1_close = rates[1].close;
   double r1_high = rates[1].high, r1_low   = rates[1].low;
   double r2_open = rates[2].open, r2_close = rates[2].close;
   double r2_high = rates[2].high, r2_low   = rates[2].low;

   bool buySig  = (r2_close < r2_open && r1_close > r1_open && r1_close >= r2_high);
   bool sellSig = (r2_close > r2_open && r1_close < r1_open && r1_close <= r2_low);

   if(UseEMAFilter)
   {
      buySig  &= (r1_close > emaNow);
      sellSig &= (r1_close < emaNow);
   }

   datetime t1 = rates[1].time;
   if(t1 == lastSignal) return;

   int digits = (int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS);

   if(sellSig && (AllowMultiPending || !HasActivePendingOrPosition()))
   {
      if(!AllowMultiplePositions && CountEATypePositions(POSITION_TYPE_SELL) > 0) { }
      else
      {
         double entry = NormalizeDouble(r2_low, digits);
         double sl = NormalizeDouble(MathMax(r1_high,r2_high), digits);
         double slDist = sl - entry;
         if(slDist <= 0) slDist = Point()*10;
         double tp = NormalizeDouble(entry - 1.5 * slDist, digits);
         PlacePending(false, entry, sl, tp);
      }
   }

   if(buySig && (AllowMultiPending || !HasActivePendingOrPosition()))
   {
      if(!AllowMultiplePositions && CountEATypePositions(POSITION_TYPE_BUY) > 0) { }
      else
      {
         double entry = NormalizeDouble(r2_high, digits);
         double sl = NormalizeDouble(MathMin(r1_low,r2_low), digits);
         double slDist = entry - sl;
         if(slDist <= 0) slDist = Point()*10;
         double tp = NormalizeDouble(entry + 1.5 * slDist, digits);
         PlacePending(true, entry, sl, tp);
      }
   }

   lastSignal = t1;
}
