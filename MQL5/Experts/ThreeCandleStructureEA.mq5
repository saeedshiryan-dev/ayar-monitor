//+------------------------------------------------------------------+
//| ThreeCandleStructureEA.mq5                                       |
//| Prototype: mechanical core for the approved Three-Candle rules.  |
//| This build detects the 3 valid consecutive wick-break sequence   |
//| and reports confirmations. It DOES NOT place orders yet.          |
//| No discretionary/qualitative rules have been converted to guesses.|
//+------------------------------------------------------------------+
#property strict
#property version   "0.10"
#property description "Three-candle structure detector prototype; trade execution is intentionally disabled."

input ENUM_TIMEFRAMES InpStructureTF = PERIOD_H4;
input bool InpPrintEvents = true;

datetime g_lastBarTime = 0;

// The approved rule defines a valid correction step as a wick breach of
// the immediately preceding candle's low/high. Inside Bars are ignored.
// A complete automated trade path also needs the documented OB selection,
// qualitative OB ranking and multi-timeframe state machine to be made
// fully deterministic. Those are not guessed in this prototype.

struct SequenceState
{
   int count;
   datetime referenceTime;
   double referenceHigh;
   double referenceLow;
   datetime lastCountedTime;
};

SequenceState g_bearishCorrection; // 3 down-side wick breaches => swing high confirmed
SequenceState g_bullishCorrection; // 3 up-side wick breaches => swing low confirmed

void ResetSequence(SequenceState &s)
{
   s.count = 0;
   s.referenceTime = 0;
   s.referenceHigh = 0.0;
   s.referenceLow = 0.0;
   s.lastCountedTime = 0;
}

bool IsInsideBar(const MqlRates &current, const MqlRates &previous)
{
   return (current.high <= previous.high && current.low >= previous.low);
}

bool IsBullish(const MqlRates &bar) { return bar.close > bar.open; }
bool IsBearish(const MqlRates &bar) { return bar.close < bar.open; }

void Report(const string message)
{
   if(InpPrintEvents)
      Print("[ThreeCandleStructure] ", message);
}

void OnNewClosedBar(const MqlRates &rates[])
{
   // rates[0] is the newest closed bar; rates[1] is the bar before it.
   // Called with series indexing and enough bars loaded.
   const MqlRates current  = rates[0];
   const MqlRates previous = rates[1];

   if(IsInsideBar(current, previous))
   {
      // Inside Bar is excluded and does not advance either count.
      Report("Inside Bar excluded from three-step count at "
             + TimeToString(current.time));
      return;
   }

   // Downward correction step: current wick breaches previous low.
   if(current.low < previous.low)
   {
      if(g_bearishCorrection.lastCountedTime != current.time)
      {
         g_bearishCorrection.count++;
         g_bearishCorrection.lastCountedTime = current.time;
         Report("Down-side valid wick break #"
                + IntegerToString(g_bearishCorrection.count)
                + " at " + TimeToString(current.time));
      }

      if(g_bearishCorrection.count >= 3)
      {
         Report("SWING HIGH CONFIRMED (3 valid chained wick breaks). "
                "Trade signal not emitted by this prototype.");
         ResetSequence(g_bearishCorrection);
      }
   }

   // Upward correction step: current wick breaches previous high.
   if(current.high > previous.high)
   {
      if(g_bullishCorrection.lastCountedTime != current.time)
      {
         g_bullishCorrection.count++;
         g_bullishCorrection.lastCountedTime = current.time;
         Report("Up-side valid wick break #"
                + IntegerToString(g_bullishCorrection.count)
                + " at " + TimeToString(current.time));
      }

      if(g_bullishCorrection.count >= 3)
      {
         Report("SWING LOW CONFIRMED (3 valid chained wick breaks). "
                "Trade signal not emitted by this prototype.");
         ResetSequence(g_bullishCorrection);
      }
   }
}

int OnInit()
{
   ResetSequence(g_bearishCorrection);
   ResetSequence(g_bullishCorrection);
   g_lastBarTime = 0;
   Report("Initialized. Order placement is DISABLED in prototype v0.10.");
   return INIT_SUCCEEDED;
}

void OnTick()
{
   MqlRates rates[];
   ArraySetAsSeries(rates, true);

   // Need the latest two closed candles and current bar timestamp.
   if(CopyRates(_Symbol, InpStructureTF, 0, 3, rates) < 3)
      return;

   // Process once per new candle. rates[1] is the latest fully closed bar.
   if(rates[0].time == g_lastBarTime)
      return;
   g_lastBarTime = rates[0].time;

   // Present the last closed bar as rates[0], prior closed as rates[1].
   MqlRates closedRates[];
   ArrayResize(closedRates, 2);
   ArraySetAsSeries(closedRates, true);
   closedRates[0] = rates[1];
   closedRates[1] = rates[2];

   OnNewClosedBar(closedRates);
}

void OnDeinit(const int reason)
{
   Report("Stopped. reason=" + IntegerToString(reason));
}
