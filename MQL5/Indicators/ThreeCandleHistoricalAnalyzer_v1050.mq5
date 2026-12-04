//+------------------------------------------------------------------+
//| ThreeCandleHistoricalAnalyzer_v1050.mq5                           |
//| Manual per-timeframe seed + chronological structure reconstruction|
//+------------------------------------------------------------------+
#property strict
#property version   "1.050"
#property description "Three-candle market structure with independent D1/H4/H1 manual anchors"
#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots   0

enum ENUM_SEED_TREND
{
   SEED_BEARISH = -1,
   SEED_BULLISH = 1
};

input group "Daily (D1) - initial protected levels"
input bool InpAnalyzeD1 = true;
input int InpD1HistoryBars = 450; // 300..600
input ENUM_SEED_TREND InpD1InitialTrend = SEED_BULLISH;
input double InpD1ProtectedHigh = 0.0;
input datetime InpD1ProtectedHighTime = D'2026.01.01 00:00';
input double InpD1ProtectedLow = 0.0;
input datetime InpD1ProtectedLowTime = D'2026.01.01 00:00';

input group "Four Hours (H4) - initial protected levels"
input bool InpAnalyzeH4 = true;
input int InpH4HistoryBars = 2300;
input ENUM_SEED_TREND InpH4InitialTrend = SEED_BULLISH;
input double InpH4ProtectedHigh = 0.0;
input datetime InpH4ProtectedHighTime = D'2026.01.01 00:00';
input double InpH4ProtectedLow = 0.0;
input datetime InpH4ProtectedLowTime = D'2026.01.01 00:00';

input group "One Hour (H1) - initial protected levels"
input bool InpAnalyzeH1 = true;
input int InpH1HistoryBars = 9000;
input ENUM_SEED_TREND InpH1InitialTrend = SEED_BULLISH;
input double InpH1ProtectedHigh = 0.0;
input datetime InpH1ProtectedHighTime = D'2026.01.01 00:00';
input double InpH1ProtectedLow = 0.0;
input datetime InpH1ProtectedLowTime = D'2026.01.01 00:00';

input group "Display and refresh"
input bool InpDrawReferenceLevels = true;
input bool InpDrawProtectedLevels = true;
input bool InpDrawSeedMarkers = true;
input int InpRefreshSeconds = 10;

string PREFIX = "3CHA1050_";
bool g_ready = false;
datetime g_d1 = 0, g_h4 = 0, g_h1 = 0;

struct SLevel
{
   double price;
   datetime time;
   bool valid;
};

struct SEngine
{
   int trend;
   SLevel protectedHigh;
   SLevel protectedLow;
   SLevel referenceHigh;
   SLevel referenceLow;
   SLevel correctionExtreme;
   bool threeCandleConfirmed;
   int chainCount;
};

bool IsInside(const MqlRates &r[], const int i)
{
   if(i <= 0) return false;
   return (r[i].high <= r[i-1].high && r[i].low >= r[i-1].low);
}

void SetLevel(SLevel &level, const double price, const datetime when)
{
   level.price = price;
   level.time = when;
   level.valid = true;
}

void ResetChain(SEngine &s)
{
   s.chainCount = 0;
}

void InitEngine(SEngine &s,
                const int trend,
                const double protectedHigh,
                const datetime protectedHighTime,
                const double protectedLow,
                const datetime protectedLowTime)
{
   s.trend = trend;
   SetLevel(s.protectedHigh, protectedHigh, protectedHighTime);
   SetLevel(s.protectedLow, protectedLow, protectedLowTime);
   s.referenceHigh.valid = false;
   s.referenceLow.valid = false;
   s.correctionExtreme.valid = false;
   s.chainCount = 0;

   // Both supplied levels are treated as already established protected levels.
   // The next continuation leg starts in the post-confirmation state.
   s.threeCandleConfirmed = true;

   if(trend == 1)
   {
      SetLevel(s.referenceHigh, protectedHigh, protectedHighTime);
      SetLevel(s.referenceLow, protectedLow, protectedLowTime);
      SetLevel(s.correctionExtreme, protectedLow, protectedLowTime);
   }
   else
   {
      SetLevel(s.referenceLow, protectedLow, protectedLowTime);
      SetLevel(s.referenceHigh, protectedHigh, protectedHighTime);
      SetLevel(s.correctionExtreme, protectedHigh, protectedHighTime);
   }
}

void TrackCorrection(SEngine &s, const MqlRates &bar)
{
   if(s.trend == 1)
   {
      if(!s.correctionExtreme.valid || bar.low < s.correctionExtreme.price)
         SetLevel(s.correctionExtreme, bar.low, bar.time);
   }
   else
   {
      if(!s.correctionExtreme.valid || bar.high > s.correctionExtreme.price)
         SetLevel(s.correctionExtreme, bar.high, bar.time);
   }
}

// A valid count candle must wick-break the immediately preceding candle.
// Inside bars are ignored entirely and do not interrupt the chain.
bool CountThree(const MqlRates &rates[], const int i, SEngine &s)
{
   if(i <= 0 || IsInside(rates, i))
      return false;

   bool validBreak = false;
   if(s.trend == 1)
      validBreak = (rates[i].low < rates[i-1].low);
   else
      validBreak = (rates[i].high > rates[i-1].high);

   if(validBreak)
   {
      s.chainCount++;
      if(s.chainCount >= 3)
      {
         ResetChain(s);
         return true;
      }
   }
   else
   {
      // A non-qualifying non-inside candle interrupts the valid chain.
      ResetChain(s);
   }
   return false;
}

void ReverseToBear(SEngine &s, const MqlRates &bar)
{
   s.trend = -1;
   SetLevel(s.protectedLow, bar.low, bar.time);
   if(!s.protectedHigh.valid || bar.high > s.protectedHigh.price)
      SetLevel(s.protectedHigh, bar.high, bar.time);
   SetLevel(s.referenceLow, bar.low, bar.time);
   SetLevel(s.referenceHigh, s.protectedHigh.price, s.protectedHigh.time);
   SetLevel(s.correctionExtreme, bar.high, bar.time);
   s.threeCandleConfirmed = false;
   ResetChain(s);
}

void ReverseToBull(SEngine &s, const MqlRates &bar)
{
   s.trend = 1;
   SetLevel(s.protectedHigh, bar.high, bar.time);
   if(!s.protectedLow.valid || bar.low < s.protectedLow.price)
      SetLevel(s.protectedLow, bar.low, bar.time);
   SetLevel(s.referenceHigh, bar.high, bar.time);
   SetLevel(s.referenceLow, s.protectedLow.price, s.protectedLow.time);
   SetLevel(s.correctionExtreme, bar.low, bar.time);
   s.threeCandleConfirmed = false;
   ResetChain(s);
}

void ProcessBull(const MqlRates &rates[], const int i, SEngine &s)
{
   const MqlRates bar = rates[i];
   const double oldProtectedLow = s.protectedLow.price;

   // A close above the current protected high immediately protects the
   // lowest correction point. No additional three-candle sequence is needed
   // for this protected-low update.
   if(bar.close > s.protectedHigh.price)
   {
      TrackCorrection(s, bar);
      if(s.correctionExtreme.valid)
         s.protectedLow = s.correctionExtreme;

      // Start tracking the next protected high from this new impulse leg.
      SetLevel(s.referenceHigh, bar.high, bar.time);
      SetLevel(s.correctionExtreme, bar.low, bar.time);
      s.threeCandleConfirmed = false;
      ResetChain(s);
      return;
   }

   TrackCorrection(s, bar);

   bool newReference = (bar.high > s.referenceHigh.price);
   if(newReference)
   {
      // A higher high defines the new reference candle for the next chain.
      SetLevel(s.referenceHigh, bar.high, bar.time);
      SetLevel(s.correctionExtreme, bar.low, bar.time);
      ResetChain(s);
      // The protected-low penetration on this candle is still processed below.
   }

   bool completedNow = false;
   if(!newReference)
      completedNow = CountThree(rates, i, s);

   if(completedNow)
   {
      SetLevel(s.protectedHigh, s.referenceHigh.price, s.referenceHigh.time);
      s.threeCandleConfirmed = true;
   }

   bool penetratedProtectedLow = (bar.low < oldProtectedLow);
   if(penetratedProtectedLow)
   {
      // The third confirming candle is included: if it closes below the
      // protected low, the structure changes on that same candle.
      if(s.threeCandleConfirmed && bar.close < oldProtectedLow)
      {
         ReverseToBear(s, bar);
         return;
      }

      // Before confirmation, even a close below only moves the protected
      // low to this candle's Low. After confirmation, a wick-only breach
      // also moves it, provided the candle closes back above the old level.
      if(!s.threeCandleConfirmed || bar.close >= oldProtectedLow)
         SetLevel(s.protectedLow, bar.low, bar.time);
   }
}

void ProcessBear(const MqlRates &rates[], const int i, SEngine &s)
{
   const MqlRates bar = rates[i];
   const double oldProtectedHigh = s.protectedHigh.price;

   // A close below the current protected low immediately protects the
   // highest correction point. No additional three-candle sequence is needed
   // for this protected-high update.
   if(bar.close < s.protectedLow.price)
   {
      TrackCorrection(s, bar);
      if(s.correctionExtreme.valid)
         s.protectedHigh = s.correctionExtreme;

      SetLevel(s.referenceLow, bar.low, bar.time);
      SetLevel(s.correctionExtreme, bar.high, bar.time);
      s.threeCandleConfirmed = false;
      ResetChain(s);
      return;
   }

   TrackCorrection(s, bar);

   bool newReference = (bar.low < s.referenceLow.price);
   if(newReference)
   {
      SetLevel(s.referenceLow, bar.low, bar.time);
      SetLevel(s.correctionExtreme, bar.high, bar.time);
      ResetChain(s);
   }

   bool completedNow = false;
   if(!newReference)
      completedNow = CountThree(rates, i, s);

   if(completedNow)
   {
      SetLevel(s.protectedLow, s.referenceLow.price, s.referenceLow.time);
      s.threeCandleConfirmed = true;
   }

   bool penetratedProtectedHigh = (bar.high > oldProtectedHigh);
   if(penetratedProtectedHigh)
   {
      if(s.threeCandleConfirmed && bar.close > oldProtectedHigh)
      {
         ReverseToBull(s, bar);
         return;
      }

      if(!s.threeCandleConfirmed || bar.close <= oldProtectedHigh)
         SetLevel(s.protectedHigh, bar.high, bar.time);
   }
}

void DrawLevel(const string name,
               const datetime fromTime,
               const double price,
               const datetime toTime,
               const color clr,
               const ENUM_LINE_STYLE style,
               const int width)
{
   if(fromTime <= 0 || toTime <= fromTime) return;
   if(ObjectCreate(0, name, OBJ_TREND, 0, fromTime, price, toTime, price))
   {
      ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_STYLE, style);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }
}

void DrawMarker(const string name, const datetime when, const double price,
                const color clr, const int arrowCode)
{
   if(when <= 0) return;
   if(ObjectCreate(0, name, OBJ_ARROW, 0, when, price))
   {
      ObjectSetInteger(0, name, OBJPROP_ARROWCODE, arrowCode);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   }
}

void DeleteObjects()
{
   for(int i = ObjectsTotal(0, 0, -1) - 1; i >= 0; i--)
   {
      string name = ObjectName(0, i, 0, -1);
      if(StringFind(name, PREFIX) == 0)
         ObjectDelete(0, name);
   }
}

void AnalyzeTF(const ENUM_TIMEFRAMES tf,
               const int requestedBars,
               const int initialTrend,
               const double initialPH,
               const datetime initialPHTime,
               const double initialPL,
               const datetime initialPLTime,
               const string tfKey)
{
   if(initialPH <= 0.0 || initialPL <= 0.0 ||
      initialPHTime <= 0 || initialPLTime <= 0)
   {
      Print("[3CHA1050] ", tfKey,
            " not configured: enter both initial protected prices and times.");
      return;
   }

   int phShift = iBarShift(_Symbol, tf, initialPHTime, false);
   int plShift = iBarShift(_Symbol, tf, initialPLTime, false);
   if(phShift < 0 || plShift < 0)
   {
      Print("[3CHA1050] ", tfKey, " anchor time is outside available chart history.");
      return;
   }

   datetime phBarTime = iTime(_Symbol, tf, phShift);
   datetime plBarTime = iTime(_Symbol, tf, plShift);
   datetime anchorStart = (phBarTime > plBarTime ? phBarTime : plBarTime);

   MqlRates rates[];
   ArraySetAsSeries(rates, false);
   ResetLastError();
   int copied = CopyRates(_Symbol, tf, 0, requestedBars, rates);
   if(copied < 10)
   {
      Print("[3CHA1050] ", tfKey, " insufficient history. err=", GetLastError());
      return;
   }
   ArraySetAsSeries(rates, false);

   int n = copied;
   if(rates[n-1].time == iTime(_Symbol, tf, 0))
      n--; // exclude the still-forming candle
   if(n < 10) return;

   if(anchorStart < rates[0].time)
   {
      Print("[3CHA1050] ", tfKey,
            " anchor predates loaded history. Increase history bars or move anchor forward.");
      return;
   }

   int firstBar = 0;
   while(firstBar < n && rates[firstBar].time <= anchorStart)
      firstBar++;

   if(firstBar >= n)
   {
      Print("[3CHA1050] ", tfKey, " no closed candles exist after the selected anchor.");
      return;
   }

   SEngine engine;
   InitEngine(engine, initialTrend, initialPH, phBarTime, initialPL, plBarTime);

   for(int i = firstBar; i < n; i++)
   {
      if(engine.trend == 1)
         ProcessBull(rates, i, engine);
      else
         ProcessBear(rates, i, engine);
   }

   datetime endTime = rates[n-1].time + PeriodSeconds(tf);
   if(InpDrawProtectedLevels)
   {
      if(engine.protectedHigh.valid)
         DrawLevel(PREFIX+tfKey+"_PROTECTED_HIGH", engine.protectedHigh.time,
                   engine.protectedHigh.price, endTime, clrMagenta, STYLE_SOLID, 3);
      if(engine.protectedLow.valid)
         DrawLevel(PREFIX+tfKey+"_PROTECTED_LOW", engine.protectedLow.time,
                   engine.protectedLow.price, endTime, clrGold, STYLE_SOLID, 3);
   }

   if(InpDrawReferenceLevels)
   {
      if(engine.referenceHigh.valid)
         DrawLevel(PREFIX+tfKey+"_REFERENCE_HIGH", engine.referenceHigh.time,
                   engine.referenceHigh.price, endTime, clrDodgerBlue, STYLE_DASH, 1);
      if(engine.referenceLow.valid)
         DrawLevel(PREFIX+tfKey+"_REFERENCE_LOW", engine.referenceLow.time,
                   engine.referenceLow.price, endTime, clrOrange, STYLE_DASH, 1);
   }

   if(InpDrawSeedMarkers)
   {
      DrawMarker(PREFIX+tfKey+"_SEED_PH", phBarTime, initialPH, clrMagenta, 234);
      DrawMarker(PREFIX+tfKey+"_SEED_PL", plBarTime, initialPL, clrGold, 233);
   }

   Print("[3CHA1050] ", tfKey,
         " replayBars=", n-firstBar,
         " seedTrend=", (initialTrend > 0 ? "BULL" : "BEAR"),
         " currentTrend=", (engine.trend > 0 ? "BULL" : "BEAR"),
         " PH=", DoubleToString(engine.protectedHigh.price, _Digits),
         " PL=", DoubleToString(engine.protectedLow.price, _Digits),
         " phase=", (engine.threeCandleConfirmed ? "CONFIRMED" : "WAITING_3C"));
}

void RefreshAll()
{
   if(InpAnalyzeD1)
      AnalyzeTF(PERIOD_D1, MathMax(300, MathMin(600, InpD1HistoryBars)),
                (int)InpD1InitialTrend, InpD1ProtectedHigh, InpD1ProtectedHighTime,
                InpD1ProtectedLow, InpD1ProtectedLowTime, "D1");

   if(InpAnalyzeH4)
      AnalyzeTF(PERIOD_H4, MathMax(100, InpH4HistoryBars),
                (int)InpH4InitialTrend, InpH4ProtectedHigh, InpH4ProtectedHighTime,
                InpH4ProtectedLow, InpH4ProtectedLowTime, "H4");

   if(InpAnalyzeH1)
      AnalyzeTF(PERIOD_H1, MathMax(100, InpH1HistoryBars),
                (int)InpH1InitialTrend, InpH1ProtectedHigh, InpH1ProtectedHighTime,
                InpH1ProtectedLow, InpH1ProtectedLowTime, "H1");

   ChartRedraw(0);
}

int OnInit()
{
   if(InpD1HistoryBars < 300 || InpD1HistoryBars > 600)
      return INIT_PARAMETERS_INCORRECT;

   PREFIX = PREFIX + (string)ChartID() + "_";
   DeleteObjects();
   RefreshAll();

   g_d1 = iTime(_Symbol, PERIOD_D1, 0);
   g_h4 = iTime(_Symbol, PERIOD_H4, 0);
   g_h1 = iTime(_Symbol, PERIOD_H1, 0);

   if(InpRefreshSeconds > 0)
      EventSetTimer(InpRefreshSeconds);

   g_ready = true;
   return INIT_SUCCEEDED;
}

void OnTimer()
{
   if(!g_ready) return;

   datetime d1 = iTime(_Symbol, PERIOD_D1, 0);
   datetime h4 = iTime(_Symbol, PERIOD_H4, 0);
   datetime h1 = iTime(_Symbol, PERIOD_H1, 0);

   if(d1 != g_d1 || h4 != g_h4 || h1 != g_h1)
   {
      DeleteObjects();
      RefreshAll();
      g_d1 = d1;
      g_h4 = h4;
      g_h1 = h1;
   }
}

int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
{
   return rates_total;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   DeleteObjects();
}
