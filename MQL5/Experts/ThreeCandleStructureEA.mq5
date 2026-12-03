//+------------------------------------------------------------------+
//| ThreeCandleStructureEA.mq5                                       |
//| XAUUSD Expert Advisor - first executable backtest build           |
//| Based only on the approved Three-Candle strategy documents.       |
//+------------------------------------------------------------------+
#property strict
#property version   "100.200"
#property description "Three-Candle Structure EA for XAUUSD. See implementation notes in the repository."

#include <Trade/Trade.mqh>

input double InpLots = 0.10;                 // Fixed volume; user-adjustable execution setting
input ulong  InpMagic = 3122026;
input int    InpDeviationPoints = 30;
input int    InpHistoryBars = 150000; // enough for a year of M5 history plus daily anchor data
input double InpGoldPip = 0.01;              // XAUUSD: 1 pip = $0.01
input int    InpStopBufferPips = 10;         // Approved: 10 pips = $0.10
input bool   InpEnableDailyPath = true;      // D1 -> H4 -> H1
input bool   InpEnableH4Path = true;         // H4 -> H1 -> M15
input bool   InpEnableH1Path = true;         // H1 -> M15 -> M5
input bool   InpRequireHedgingForConcurrentTrades = true;
input bool   InpStrictPartialVolumeSplits = true;
input bool   InpLogEvents = true;

CTrade g_trade;

struct SAnchor
{
   bool ready;
   double high;
   datetime highTime;
   double low;
   datetime lowTime;
};

struct SStructure
{
   bool ready;
   int direction;                // 1 bullish, -1 bearish, 0 not initialized
   double swingHigh;
   datetime swingHighTime;
   double swingLow;
   datetime swingLowTime;
   double protectedLevel;
};

struct SOrderBlock
{
   bool valid;
   int direction;
   double low;
   double high;
   datetime candleTime;
   datetime breakoutTime;
   ENUM_TIMEFRAMES timeframe;
};

struct SConfirm
{
   bool valid;
   datetime time;
   double low;
   double high;
};

struct SPositionState
{
   ulong ticket;
   int direction;
   double initialVolume;
   double tp1;
   double tp2;
   double tp3;
   bool tp1PartialClosed;
   bool tp1StopMoved;
   bool tp2PartialClosed;
   bool tp2StopMoved;
};

SAnchor g_anchor;
SPositionState g_positions[];
datetime g_lastEntryBar[3] = {0,0,0};
ENUM_TIMEFRAMES g_usedOBTf[];
datetime g_usedOBTime[];

void Log(const string msg)
{
   if(InpLogEvents) Print("[ThreeCandleEA] ", msg);
}

void ExcludeFormingBar(const ENUM_TIMEFRAMES tf, MqlRates &bars[])
{
   int n=ArraySize(bars);
   if(n<2) return;
   datetime forming=iTime(_Symbol,tf,0);
   if(forming>0 && bars[n-1].time==forming)
      ArrayResize(bars,n-1);
}

bool Bull(const MqlRates &b) { return b.close > b.open; }
bool Bear(const MqlRates &b) { return b.close < b.open; }

bool InsideBar(const MqlRates &bars[], const int i)
{
   if(i <= 0) return false;
   return (bars[i].high <= bars[i-1].high && bars[i].low >= bars[i-1].low);
}

bool LoadRates(const ENUM_TIMEFRAMES tf, const datetime fromTime, MqlRates &bars[], const int minBars=10)
{
   int capacity=InpHistoryBars;
   if(capacity<minBars) capacity=minBars;

   MqlRates tmp[];
   ArrayResize(tmp,capacity);
   ArraySetAsSeries(tmp,false);
   datetime toTime=TimeCurrent();
   if(fromTime<=0 || toTime<=fromTime)
   {
      Log("Invalid history range for "+EnumToString(tf));
      return false;
   }

   int copied=0;
   long synchronized=0;
   int lastError=0;
   for(int attempt=0;attempt<20;attempt++)
   {
      ResetLastError();
      copied=CopyRates(_Symbol,tf,fromTime,toTime,tmp);
      lastError=GetLastError();
      synchronized=0;
      SeriesInfoInteger(_Symbol,tf,SERIES_SYNCHRONIZED,synchronized);

      if(copied>=minBars && synchronized!=0)
         break;

      if(attempt<19) Sleep(100);
   }

   if(copied<minBars || synchronized==0)
   {
      Log("History not ready for "+EnumToString(tf)+
          ". CopyRates="+IntegerToString(copied)+
          " synchronized="+IntegerToString((int)synchronized)+
          " error="+IntegerToString(lastError));
      return false;
   }

   ArrayResize(bars,copied);
   ArraySetAsSeries(bars,false);
   for(int i=0;i<copied;i++) bars[i]=tmp[i];
   return true;
}

// Finds the last confirmed three-candle swing low before endIndex.
// A valid upward correction candle must wick above the immediately
// preceding candle's high. Inside Bars are ignored.
bool FindLastConfirmedLow(const MqlRates &bars[], const int endIndex,
                          double &price, datetime &pivotTime, int &confirmIndex)
{
   int reference = -1;
   int count = 0;
   bool found = false;
   int last = MathMin(endIndex, ArraySize(bars)-1);

   for(int i=0; i<=last; i++)
   {
      if(reference < 0)
      {
         if(Bear(bars[i])) reference = i;
         continue;
      }

      if(bars[i].low < bars[reference].low)
      {
         reference = i;
         count = 0;
         continue;
      }

      if(InsideBar(bars, i)) continue;

      if(i > 0 && bars[i].high > bars[i-1].high)
      {
         count++;
         if(count >= 3)
         {
            price = bars[reference].low;
            pivotTime = bars[reference].time;
            confirmIndex = i;
            found = true;
            reference = -1;
            count = 0;
         }
      }
   }
   return found;
}

// Finds the last confirmed three-candle swing high before endIndex.
// A valid downward correction candle must wick below the immediately
// preceding candle's low. Inside Bars are ignored.
bool FindLastConfirmedHigh(const MqlRates &bars[], const int endIndex,
                           double &price, datetime &pivotTime, int &confirmIndex)
{
   int reference = -1;
   int count = 0;
   bool found = false;
   int last = MathMin(endIndex, ArraySize(bars)-1);

   for(int i=0; i<=last; i++)
   {
      if(reference < 0)
      {
         if(Bull(bars[i])) reference = i;
         continue;
      }

      if(bars[i].high > bars[reference].high)
      {
         reference = i;
         count = 0;
         continue;
      }

      if(InsideBar(bars, i)) continue;

      if(i > 0 && bars[i].low < bars[i-1].low)
      {
         count++;
         if(count >= 3)
         {
            price = bars[reference].high;
            pivotTime = bars[reference].time;
            confirmIndex = i;
            found = true;
            reference = -1;
            count = 0;
         }
      }
   }
   return found;
}

// Initial anchor: maximum D1 high in the trailing 365 days and the last
// confirmed three-candle swing low preceding that high.
bool BuildAnnualAnchor()
{
   MqlRates d1[];
   datetime annualStart = TimeCurrent() - 365 * 86400;
   datetime historyStart = annualStart - 365 * 86400; // include one year before the annual-high window
   if(!LoadRates(PERIOD_D1,historyStart,d1)) return false;
   ExcludeFormingBar(PERIOD_D1,d1);
   if(ArraySize(d1)<10 || d1[0].time>annualStart+14*86400)
   {
      Log("Annual anchor rejected: available D1 history does not cover the trailing 365-day window.");
      return false;
   }

   int highIndex = -1;
   double annualHigh = -DBL_MAX;
   for(int i=0; i<ArraySize(d1); i++)
   {
      if(d1[i].time < annualStart) continue;
      if(d1[i].high > annualHigh)
      {
         annualHigh = d1[i].high;
         highIndex = i;
      }
   }
   if(highIndex < 0) return false;

   double priorLow = 0.0;
   datetime priorLowTime = 0;
   int confirmIndex = -1;
   if(!FindLastConfirmedLow(d1, highIndex-1, priorLow, priorLowTime, confirmIndex))
   {
      Log("Annual anchor not ready: no confirmed three-candle low exists before the 1-year high.");
      return false;
   }
   if(priorLowTime >= d1[highIndex].time) return false;

   g_anchor.ready = true;
   g_anchor.high = annualHigh;
   g_anchor.highTime = d1[highIndex].time;
   g_anchor.low = priorLow;
   g_anchor.lowTime = priorLowTime;

   Log("Annual anchor set: High=" + DoubleToString(g_anchor.high,_Digits) +
       " at " + TimeToString(g_anchor.highTime) +
       " | Low=" + DoubleToString(g_anchor.low,_Digits) +
       " at " + TimeToString(g_anchor.lowTime));
   return true;
}

int IndexAtOrAfter(const MqlRates &bars[], const datetime t);
void BuildPivotTrack(const MqlRates &bars[],
                     double &highAt[], datetime &highTimeAt[], datetime &highKnownAt[],
                     double &lowAt[], datetime &lowTimeAt[], datetime &lowKnownAt[]);

bool BuildStructure(const ENUM_TIMEFRAMES tf, SStructure &s, MqlRates &bars[])
{
   s.ready=false;
   if(!g_anchor.ready) return false;
   if(!LoadRates(tf,g_anchor.highTime,bars)) return false;
   ExcludeFormingBar(tf,bars);
   int n=ArraySize(bars);
   if(n<10) return false;

   double highAt[],lowAt[];
   datetime highTimeAt[],highKnownAt[],lowTimeAt[],lowKnownAt[];
   BuildPivotTrack(bars,highAt,highTimeAt,highKnownAt,lowAt,lowTimeAt,lowKnownAt);

   // Initial state is explicitly supplied by the user:
   // one-year high + the preceding confirmed three-candle low.
   int direction=1;
   bool structureConfirmed=true;
   double protectedLevel=g_anchor.low;
   double swingHigh=g_anchor.high;
   double swingLow=g_anchor.low;
   datetime swingHighTime=g_anchor.highTime;
   datetime swingLowTime=g_anchor.lowTime;

   double correctionExtreme=1.0e100;
   bool trackingCorrection=true;     // correction after the annual high
   datetime seenHighKnown=g_anchor.highTime;
   datetime seenLowKnown=g_anchor.lowTime;

   for(int i=0;i<n;i++)
   {
      if(bars[i].time<g_anchor.highTime+PeriodSeconds(PERIOD_D1)) continue;

      // Update confirmed swing references only when their third valid
      // wick-break candle has closed.
      if(highKnownAt[i]>seenHighKnown)
      {
         swingHigh=highAt[i];
         swingHighTime=highTimeAt[i];
         seenHighKnown=highKnownAt[i];
         if(direction==1)
         {
            structureConfirmed=true;
            correctionExtreme=1.0e100;
            datetime correctionStart=(swingHighTime==g_anchor.highTime ? g_anchor.highTime+PeriodSeconds(PERIOD_D1) : swingHighTime);
            int start=IndexAtOrAfter(bars,correctionStart);
            for(int k=MathMax(0,start);k<=i;k++)
               correctionExtreme=MathMin(correctionExtreme,bars[k].low);
            trackingCorrection=true;
         }
      }

      if(lowKnownAt[i]>seenLowKnown)
      {
         swingLow=lowAt[i];
         swingLowTime=lowTimeAt[i];
         seenLowKnown=lowKnownAt[i];
         if(direction==-1)
         {
            structureConfirmed=true;
            correctionExtreme=-1.0e100;
            int start=IndexAtOrAfter(bars,swingLowTime);
            for(int k=MathMax(0,start);k<=i;k++)
               correctionExtreme=MathMax(correctionExtreme,bars[k].high);
            trackingCorrection=true;
         }
      }

      if(direction==1)
      {
         if(trackingCorrection)
            correctionExtreme=MathMin(correctionExtreme,bars[i].low);

         // The lowest point of the correction becomes protected only after
         // a candle closes above the previously confirmed swing high.
         if(trackingCorrection && bars[i].close>swingHigh)
         {
            protectedLevel=correctionExtreme;
            trackingCorrection=false;
         }

         if(bars[i].low<protectedLevel)
         {
            if(structureConfirmed && bars[i].close<protectedLevel)
            {
               direction=-1;
               protectedLevel=swingHigh;
               structureConfirmed=false;
               correctionExtreme=bars[i].high;
               trackingCorrection=true;
            }
            else
               protectedLevel=bars[i].low;
         }
      }
      else
      {
         if(trackingCorrection)
            correctionExtreme=MathMax(correctionExtreme,bars[i].high);

         // Symmetric rule: the highest correction point becomes protected
         // only after a candle closes below the previously confirmed swing low.
         if(trackingCorrection && bars[i].close<swingLow)
         {
            protectedLevel=correctionExtreme;
            trackingCorrection=false;
         }

         if(bars[i].high>protectedLevel)
         {
            if(structureConfirmed && bars[i].close>protectedLevel)
            {
               direction=1;
               protectedLevel=swingLow;
               structureConfirmed=false;
               correctionExtreme=bars[i].low;
               trackingCorrection=true;
            }
            else
               protectedLevel=bars[i].high;
         }
      }
   }

   // Retain the latest confirmed pivot prices for OB and target calculations.
   s.direction=direction;
   s.protectedLevel=protectedLevel;
   s.swingHigh=swingHigh;
   s.swingHighTime=swingHighTime;
   s.swingLow=swingLow;
   s.swingLowTime=swingLowTime;
   s.ready=true;
   return true;
}

int IndexAtOrAfter(const MqlRates &bars[], const datetime t)
{
   for(int i=0; i<ArraySize(bars); i++)
      if(bars[i].time >= t) return i;
   return -1;
}

// Track the most recently confirmed structural levels at every bar.
// This lets OB validation use only information that existed at that point.
void BuildPivotTrack(const MqlRates &bars[],
                     double &highAt[], datetime &highTimeAt[], datetime &highKnownAt[],
                     double &lowAt[], datetime &lowTimeAt[], datetime &lowKnownAt[])
{
   int n=ArraySize(bars);
   ArrayResize(highAt,n); ArrayResize(highTimeAt,n); ArrayResize(highKnownAt,n);
   ArrayResize(lowAt,n);  ArrayResize(lowTimeAt,n);  ArrayResize(lowKnownAt,n);

   double lastHigh=g_anchor.high, lastLow=g_anchor.low;
   datetime lastHighTime=g_anchor.highTime, lastLowTime=g_anchor.lowTime;
   datetime highKnown=g_anchor.highTime, lowKnown=g_anchor.lowTime;
   int highRef=-1, lowRef=-1, downCount=0, upCount=0;

   for(int i=0;i<n;i++)
   {
      if(bars[i].time>=g_anchor.highTime+PeriodSeconds(PERIOD_D1))
      {
         if(highRef<0)
         {
            if(Bull(bars[i])) highRef=i;
         }
         else if(bars[i].high>bars[highRef].high)
         {
            highRef=i;
            downCount=0;
         }
         else if(!InsideBar(bars,i) && i>0 && bars[i].low<bars[i-1].low)
         {
            downCount++;
            if(downCount>=3)
            {
               lastHigh=bars[highRef].high;
               lastHighTime=bars[highRef].time;
               highKnown=bars[i].time;
               highRef=-1;
               downCount=0;
            }
         }

         if(lowRef<0)
         {
            if(Bear(bars[i])) lowRef=i;
         }
         else if(bars[i].low<bars[lowRef].low)
         {
            lowRef=i;
            upCount=0;
         }
         else if(!InsideBar(bars,i) && i>0 && bars[i].high>bars[i-1].high)
         {
            upCount++;
            if(upCount>=3)
            {
               lastLow=bars[lowRef].low;
               lastLowTime=bars[lowRef].time;
               lowKnown=bars[i].time;
               lowRef=-1;
               upCount=0;
            }
         }
      }

      highAt[i]=lastHigh; highTimeAt[i]=lastHighTime; highKnownAt[i]=highKnown;
      lowAt[i]=lastLow;   lowTimeAt[i]=lastLowTime;   lowKnownAt[i]=lowKnown;
   }
}

ENUM_TIMEFRAMES LowerTimeframe(const ENUM_TIMEFRAMES tf)
{
   if(tf==PERIOD_D1) return PERIOD_H4;
   if(tf==PERIOD_H4) return PERIOD_H1;
   if(tf==PERIOD_H1) return PERIOD_M15;
   if(tf==PERIOD_M15) return PERIOD_M5;
   return PERIOD_CURRENT; // No extra lower timeframe is invented for M5.
}

bool HasStructureBreakSince(const ENUM_TIMEFRAMES tf, const int direction,
                             const datetime since, SConfirm &confirm)
{
   confirm.valid=false;
   MqlRates bars[];
   if(!LoadRates(tf,g_anchor.highTime,bars)) return false;
   ExcludeFormingBar(tf,bars);
   if(ArraySize(bars)<10) return false;

   double highAt[],lowAt[];
   datetime highTimeAt[],highKnownAt[],lowTimeAt[],lowKnownAt[];
   BuildPivotTrack(bars,highAt,highTimeAt,highKnownAt,lowAt,lowTimeAt,lowKnownAt);

   // Use only the structural level already known at the moment of the
   // upper-timeframe OB touch; never use a pivot confirmed afterwards.
   int startIndex=-1;
   for(int i=0;i<ArraySize(bars);i++)
   {
      if(bars[i].time<=since) startIndex=i;
      else break;
   }
   if(startIndex<1) return false;

   double level=(direction==1?highAt[startIndex]:lowAt[startIndex]);
   datetime known=(direction==1?highKnownAt[startIndex]:lowKnownAt[startIndex]);
   if(known<=0 || known>since) return false;

   for(int i=startIndex+1;i<ArraySize(bars);i++)
   {
      if(bars[i].time<=since) continue;
      if(direction==1 && bars[i].close>level)
      {
         confirm.valid=true;
         confirm.time=bars[i].time;
         confirm.low=bars[i].low;
         confirm.high=bars[i].high;
         return true;
      }
      if(direction==-1 && bars[i].close<level)
      {
         confirm.valid=true;
         confirm.time=bars[i].time;
         confirm.low=bars[i].low;
         confirm.high=bars[i].high;
         return true;
      }
   }
   return false;
}

bool FindNearestValidOB(const ENUM_TIMEFRAMES tf, const int direction,
                        const double currentPrice, SOrderBlock &ob)
{
   SStructure st;
   MqlRates bars[];
   ob.valid=false;
   if(!BuildStructure(tf,st,bars)) return false;

   double highAt[],lowAt[];
   datetime highTimeAt[],highKnownAt[],lowTimeAt[],lowKnownAt[];
   BuildPivotTrack(bars,highAt,highTimeAt,highKnownAt,lowAt,lowTimeAt,lowKnownAt);

   double bestDistance=1.0e100;
   datetime bestCandleTime=0;
   SOrderBlock best;
   ZeroMemory(best);
   best.valid=false;
   bool found=false;

   // Evaluate confirmed structural breaks and choose the closest valid OB.
   for(int j=1;j<ArraySize(bars);j++)
   {
      if(bars[j].time<g_anchor.highTime+PeriodSeconds(PERIOD_D1)) continue;
      if(direction==1)
      {
         double level=highAt[j-1];
         datetime known=highKnownAt[j-1];
         if(known<=0 || bars[j].time<=known) continue;
         if(!(bars[j].close>level && bars[j-1].close<=level)) continue;

         int knownIndex=IndexAtOrAfter(bars,known);
         int candidate=-1;
         for(int k=j-1;k>knownIndex;k--)
            if(Bear(bars[k])) { candidate=k; break; }
         if(candidate<0) continue;

         double zl=bars[candidate].low, zh=bars[candidate].high;
         bool invalid=false;
         for(int k=candidate+1;k<ArraySize(bars);k++)
            if(bars[k].close<zl) { invalid=true; break; }
         if(invalid || currentPrice<zl) continue;

         double distance=(currentPrice>zh?currentPrice-zh:0.0);
         if(!found || distance<bestDistance ||
            (MathAbs(distance-bestDistance)<_Point && bars[candidate].time>bestCandleTime))
         {
            found=true; bestDistance=distance; bestCandleTime=bars[candidate].time;
            best.valid=true; best.direction=direction; best.low=zl; best.high=zh;
            best.candleTime=bars[candidate].time; best.breakoutTime=bars[j].time+PeriodSeconds(tf);
            best.timeframe=tf;
         }
      }
      else
      {
         double level=lowAt[j-1];
         datetime known=lowKnownAt[j-1];
         if(known<=0 || bars[j].time<=known) continue;
         if(!(bars[j].close<level && bars[j-1].close>=level)) continue;

         int knownIndex=IndexAtOrAfter(bars,known);
         int candidate=-1;
         for(int k=j-1;k>knownIndex;k--)
            if(Bull(bars[k])) { candidate=k; break; }
         if(candidate<0) continue;

         double zl=bars[candidate].low, zh=bars[candidate].high;
         bool invalid=false;
         for(int k=candidate+1;k<ArraySize(bars);k++)
            if(bars[k].close>zh) { invalid=true; break; }
         if(invalid || currentPrice>zh) continue;

         double distance=(currentPrice<zl?zl-currentPrice:0.0);
         if(!found || distance<bestDistance ||
            (MathAbs(distance-bestDistance)<_Point && bars[candidate].time>bestCandleTime))
         {
            found=true; bestDistance=distance; bestCandleTime=bars[candidate].time;
            best.valid=true; best.direction=direction; best.low=zl; best.high=zh;
            best.candleTime=bars[candidate].time; best.breakoutTime=bars[j].time+PeriodSeconds(tf);
            best.timeframe=tf;
         }
      }
   }

   // If the break is not visible on the OB timeframe, check one lower TF.
   if(!found)
   {
      ENUM_TIMEFRAMES lower=LowerTimeframe(tf);
      if(lower!=PERIOD_CURRENT)
      {
         datetime pivotKnown=(direction==1?highKnownAt[ArraySize(bars)-1]
                                           :lowKnownAt[ArraySize(bars)-1]);
         int pivotIndex=IndexAtOrAfter(bars,pivotKnown);
         int afterAnchorIndex=IndexAtOrAfter(bars,g_anchor.highTime+PeriodSeconds(PERIOD_D1));
         if(afterAnchorIndex>pivotIndex) pivotIndex=afterAnchorIndex;
         int candidate=-1;
         for(int k=ArraySize(bars)-1;k>pivotIndex;k--)
         {
            if(direction==1 && Bear(bars[k])) { candidate=k; break; }
            if(direction==-1 && Bull(bars[k])) { candidate=k; break; }
         }
         if(candidate>=0)
         {
            SConfirm lowerConfirm;
            if(HasStructureBreakSince(lower,direction,bars[candidate].time,lowerConfirm))
            {
               double zl=bars[candidate].low, zh=bars[candidate].high;
               bool invalid=false;
               for(int k=candidate+1;k<ArraySize(bars);k++)
               {
                  if(direction==1 && bars[k].close<zl) invalid=true;
                  if(direction==-1 && bars[k].close>zh) invalid=true;
               }
               if(!invalid && (direction==1?currentPrice>=zl:currentPrice<=zh))
               {
                  best.valid=true; best.direction=direction; best.low=zl; best.high=zh;
                  best.candleTime=bars[candidate].time;
                  best.breakoutTime=lowerConfirm.time+PeriodSeconds(lower); best.timeframe=tf;
                  found=true;
               }
            }
         }
      }
   }

   if(found) ob=best;
   return found;
}

bool TouchesOB(const MqlRates &bar, const SOrderBlock &ob)
{
   return (bar.high>=ob.low && bar.low<=ob.high);
}

datetime LatestOBTouch(const SOrderBlock &ob, const ENUM_TIMEFRAMES reactionTF)
{
   // A touch is a transition from outside the zone to an overlapping bar.
   // Staying inside the OB on subsequent bars must not reset the touch time.
   MqlRates bars[];
   if(!LoadRates(reactionTF,ob.breakoutTime,bars)) return 0;
   ExcludeFormingBar(reactionTF,bars);

   datetime latest=0;
   int n=ArraySize(bars);
   for(int i=1;i<n;i++)
   {
      if(bars[i].time<=ob.breakoutTime) continue;
      if(TouchesOB(bars[i],ob) && !TouchesOB(bars[i-1],ob))
         latest=bars[i].time;
   }

   double px=(ob.direction==1?SymbolInfoDouble(_Symbol,SYMBOL_BID)
                             :SymbolInfoDouble(_Symbol,SYMBOL_ASK));
   datetime currentBar=iTime(_Symbol,reactionTF,0);
   if(currentBar>ob.breakoutTime && px>=ob.low && px<=ob.high)
   {
      bool lastClosedTouched=(n>0 && TouchesOB(bars[n-1],ob));
      if(!lastClosedTouched && currentBar>latest)
         latest=currentBar;
   }
   return latest;
}

bool IsBullishEngulfing(const MqlRates &prev, const MqlRates &cur)
{
   return (Bear(prev) && Bull(cur) &&
           cur.open <= prev.open && cur.close >= prev.close);
}

bool IsBearishEngulfing(const MqlRates &prev, const MqlRates &cur)
{
   return (Bull(prev) && Bear(cur) &&
           cur.open >= prev.open && cur.close <= prev.close);
}

bool IsBullishPinbar(const MqlRates &b)
{
   double body = MathAbs(b.close-b.open);
   if(body <= 0.0) return false;
   double lower = MathMin(b.open,b.close)-b.low;
   double upper = b.high-MathMax(b.open,b.close);
   double range = b.high-b.low;
   if(range <= 0.0) return false;
   return (lower >= 2.0*body && upper <= body &&
           b.close >= b.low + 0.75*range);
}

bool IsBearishPinbar(const MqlRates &b)
{
   double body = MathAbs(b.close-b.open);
   if(body <= 0.0) return false;
   double upper = b.high-MathMax(b.open,b.close);
   double lower = MathMin(b.open,b.close)-b.low;
   double range = b.high-b.low;
   if(range <= 0.0) return false;
   return (upper >= 2.0*body && lower <= body &&
           b.close <= b.low + 0.25*range);
}

// Exact-entry-TF OB may only be used during its first touch.
// If price exits in the trade direction without a valid pattern, it is consumed.
bool IsWithinFirstTouchWindow(const SOrderBlock &ob,
                              const datetime patternTime,
                              bool &expired)
{
   expired=false;
   MqlRates bars[];
   if(!LoadRates(ob.timeframe,ob.breakoutTime,bars)) return false;

   int firstTouch=-1;
   for(int i=1;i<ArraySize(bars);i++)
   {
      if(bars[i].time<=ob.breakoutTime) continue;
      if(TouchesOB(bars[i],ob)) { firstTouch=i; break; }
   }
   if(firstTouch<0) return false;
   if(patternTime<bars[firstTouch].time) return false;

   // Include the first-touch candle when it is earlier than the current
   // signal candle. A signal on the first-touch candle itself remains valid.
   for(int i=firstTouch;i<ArraySize(bars);i++)
   {
      if(bars[i].time>=patternTime) break;
      if(ob.direction==1 && bars[i].high>ob.high)
      {
         expired=true;
         return false;
      }
      if(ob.direction==-1 && bars[i].low<ob.low)
      {
         expired=true;
         return false;
      }
   }
   return true;
}

bool WasOBConsumed(const ENUM_TIMEFRAMES tf, const datetime obTime)
{
   for(int i=0; i<ArraySize(g_usedOBTime); i++)
      if(g_usedOBTf[i] == tf && g_usedOBTime[i] == obTime) return true;
   return false;
}

void MarkOBConsumed(const ENUM_TIMEFRAMES tf, const datetime obTime)
{
   int n=ArraySize(g_usedOBTime);
   ArrayResize(g_usedOBTime,n+1);
   ArrayResize(g_usedOBTf,n+1);
   g_usedOBTime[n]=obTime;
   g_usedOBTf[n]=tf;
}

bool GetEntryPattern(const ENUM_TIMEFRAMES tf, const int direction,
                     SOrderBlock &entryOB, MqlRates &pattern,
                     datetime &patternTime)
{
   double px = (direction == 1 ? SymbolInfoDouble(_Symbol,SYMBOL_BID)
                               : SymbolInfoDouble(_Symbol,SYMBOL_ASK));
   if(!FindNearestValidOB(tf,direction,px,entryOB)) return false;
   if(WasOBConsumed(tf,entryOB.candleTime)) return false;

   MqlRates bars[];
   if(!LoadRates(tf, entryOB.breakoutTime, bars)) return false;
   int n=ArraySize(bars);
   if(n<3) return false;
   pattern=bars[n-2];             // last closed candle
   MqlRates prev=bars[n-3];
   patternTime=pattern.time;

   bool validPattern=false;
   if(direction==1)
      validPattern=IsBullishEngulfing(prev,pattern) || IsBullishPinbar(pattern);
   else
      validPattern=IsBearishEngulfing(prev,pattern) || IsBearishPinbar(pattern);

   bool expired=false;
   if(!IsWithinFirstTouchWindow(entryOB,patternTime,expired))
   {
      if(expired) MarkOBConsumed(tf,entryOB.candleTime);
      return false;
   }
   if(!validPattern || !TouchesOB(pattern,entryOB)) return false;
   return true;
}

bool FindWaveExtremes(const ENUM_TIMEFRAMES tf, const datetime fromTime,
                      const datetime toTime, const int direction,
                      double &waveLow, double &waveHigh)
{
   MqlRates bars[];
   if(!LoadRates(tf,fromTime,bars)) return false;
   waveLow=DBL_MAX;
   waveHigh=-DBL_MAX;
   bool found=false;
   for(int i=0; i<ArraySize(bars); i++)
   {
      if(bars[i].time < fromTime || bars[i].time > toTime) continue;
      waveLow=MathMin(waveLow,bars[i].low);
      waveHigh=MathMax(waveHigh,bars[i].high);
      found=true;
   }
   return found && waveHigh>waveLow;
}

double NormalizeVolume(double volume)
{
   double step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   double minv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   if(step<=0.0) return 0.0;
   volume=MathFloor(volume/step+1e-8)*step;
   volume=MathMin(volume,maxv);
   if(volume<minv) return 0.0;
   int digits=2;
   if(step<0.01) digits=3;
   if(step<0.001) digits=4;
   return NormalizeDouble(volume,digits);
}

bool ExactPartialSplitsAvailable(const double volume)
{
   double first=NormalizeVolume(volume*0.50);
   double second=NormalizeVolume(volume*0.175);
   double tolerance=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP)*0.0001;
   return (MathAbs(first-volume*0.50)<=tolerance &&
           MathAbs(second-volume*0.175)<=tolerance);
}

bool HasOpenPositionForThisEA()
{
   for(int i=0; i<PositionsTotal(); i++)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0) continue;
      if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC)==InpMagic)
         return true;
   }
   return false;
}

bool BuildRouteSignal(const int route, const ENUM_TIMEFRAMES trendTF,
                      const ENUM_TIMEFRAMES outerOBTF,
                      const ENUM_TIMEFRAMES confirmTF,
                      const ENUM_TIMEFRAMES entryTF)
{
   SStructure trend;
   MqlRates trendBars[];
   if(!BuildStructure(trendTF,trend,trendBars) || trend.direction==0) return false;
   int dir=trend.direction;

   double px=(dir==1?SymbolInfoDouble(_Symbol,SYMBOL_BID):SymbolInfoDouble(_Symbol,SYMBOL_ASK));
   SOrderBlock outerOB;
   if(!FindNearestValidOB(outerOBTF,dir,px,outerOB)) return false;

   datetime outerTouch=LatestOBTouch(outerOB,confirmTF);
   if(outerTouch==0) return false;

   SConfirm confirmation;
   if(!HasStructureBreakSince(confirmTF,dir,outerTouch,confirmation)) return false;

   // The route rule requires the confirming structure break/reversal to
   // occur inside the contextual higher-timeframe OB.
   if(confirmation.high<outerOB.low || confirmation.low>outerOB.high) return false;

   SOrderBlock entryOB;
   MqlRates pattern;
   datetime patternTime=0;
   if(!GetEntryPattern(entryTF,dir,entryOB,pattern,patternTime)) return false;
   datetime confirmationClosedAt=confirmation.time+PeriodSeconds(confirmTF);
   if(confirmationClosedAt > patternTime) return false;

   // The exact-entry-TF OB is a one-touch resource even when later RR or
   // execution checks reject the trade. Higher-TF OBs remain reusable.
   MarkOBConsumed(entryTF,entryOB.candleTime);

   // Pattern must overlap the complete entry-timeframe OB range.
   if(!TouchesOB(pattern,entryOB)) return false;

   // SL: the more extreme of the OB boundary and the pattern/confirmation wick,
   // plus the approved 10-pip XAUUSD buffer.
   double buffer=InpStopBufferPips*InpGoldPip;
   double entry=(dir==1?SymbolInfoDouble(_Symbol,SYMBOL_ASK)
                       :SymbolInfoDouble(_Symbol,SYMBOL_BID));
   double sl=0.0;
   if(dir==1)
   {
      double base=MathMin(entryOB.low,MathMin(pattern.low,confirmation.low));
      sl=base-buffer;
   }
   else
   {
      double base=MathMax(entryOB.high,MathMax(pattern.high,confirmation.high));
      sl=base+buffer;
   }

   // TP1: nearest opposing valid OB on the main structure timeframe.
   SOrderBlock counterOB;
   if(!FindNearestValidOB(trendTF,-dir,entry,counterOB)) return false;
   double tp1=(dir==1?counterOB.low:counterOB.high);

   double waveLow=0.0,waveHigh=0.0;
   if(!FindWaveExtremes(entryTF,entryOB.candleTime,patternTime,dir,waveLow,waveHigh))
      return false;

   double tp2=(dir==1?waveHigh:waveLow);
   double tp3=(dir==1?waveLow+1.618*(waveHigh-waveLow)
                      :waveHigh-1.618*(waveHigh-waveLow));

   if(dir==1)
   {
      if(sl>=entry || tp1<=entry || tp2<=entry || tp3<=tp2) return false;
   }
   else
   {
      if(sl<=entry || tp1>=entry || tp2>=entry || tp3>=tp2) return false;
   }

   double risk=MathAbs(entry-sl);
   double reward=MathAbs(tp1-entry);
   if(risk<=0.0 || reward/risk < 2.0) return false;

   if(InpRequireHedgingForConcurrentTrades &&
      AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING &&
      HasOpenPositionForThisEA())
   {
      Log("Netting account detected: independent same-symbol positions cannot be maintained; new entry skipped.");
      return false;
   }

   double lots=NormalizeVolume(InpLots);
   if(lots<=0.0) return false;
   if(InpStrictPartialVolumeSplits && !ExactPartialSplitsAvailable(lots)) return false;

   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(InpDeviationPoints);
   string comment=(route==0?"3C_D1":(route==1?"3C_H4":"3C_H1"));

   bool sent=false;
   if(dir==1) sent=g_trade.Buy(lots,_Symbol,0.0,sl,tp3,comment);
   else       sent=g_trade.Sell(lots,_Symbol,0.0,sl,tp3,comment);

   if(!sent)
   {
      Log("Order failed: " + g_trade.ResultRetcodeDescription());
      return false;
   }

   // Register the new position and its independent TP ladder.
   ulong newTicket=0;
   long newestTime=-1;
   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0) continue;
      if(PositionGetString(POSITION_SYMBOL)!=_Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      long t=(long)PositionGetInteger(POSITION_TIME_MSC);
      if(t>=newestTime) { newestTime=t; newTicket=ticket; }
   }

   if(newTicket>0 && PositionSelectByTicket(newTicket))
   {
      SPositionState state;
      state.ticket=newTicket;
      state.direction=dir;
      state.initialVolume=PositionGetDouble(POSITION_VOLUME);
      state.tp1=tp1;
      state.tp2=tp2;
      state.tp3=tp3;
      state.tp1PartialClosed=false;
      state.tp1StopMoved=false;
      state.tp2PartialClosed=false;
      state.tp2StopMoved=false;
      int n=ArraySize(g_positions);
      ArrayResize(g_positions,n+1);
      g_positions[n]=state;
   }

   Log(comment+" opened "+(dir==1?"BUY":"SELL")+
       " | entry="+DoubleToString(entry,_Digits)+
       " SL="+DoubleToString(sl,_Digits)+
       " TP1="+DoubleToString(tp1,_Digits)+
       " TP2="+DoubleToString(tp2,_Digits)+
       " TP3="+DoubleToString(tp3,_Digits)+
       " RR(TP1)="+DoubleToString(reward/risk,2));
   return true;
}

void RemovePositionState(const int index)
{
   int n=ArraySize(g_positions);
   if(index<0 || index>=n) return;
   for(int i=index;i<n-1;i++) g_positions[i]=g_positions[i+1];
   ArrayResize(g_positions,n-1);
}

bool ClosePartialByTicket(const ulong ticket,const double volume)
{
   double v=NormalizeVolume(volume);
   if(v<=0.0 || !PositionSelectByTicket(ticket)) return false;

   double currentVolume=PositionGetDouble(POSITION_VOLUME);
   if(v>=currentVolume) return false;

   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE)==ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      return g_trade.PositionClosePartial(ticket,v);

   // Netting accounts reduce the single position with an opposite deal.
   // The volume check above prevents accidental reversal.
   ENUM_POSITION_TYPE type=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   if(type==POSITION_TYPE_BUY)
      return g_trade.Sell(v,_Symbol,0.0,0.0,0.0,"3C partial close");
   if(type==POSITION_TYPE_SELL)
      return g_trade.Buy(v,_Symbol,0.0,0.0,0.0,"3C partial close");
   return false;
}

void ManagePositions()
{
   for(int i=ArraySize(g_positions)-1;i>=0;i--)
   {
      SPositionState st=g_positions[i];
      if(!PositionSelectByTicket(st.ticket))
      {
         RemovePositionState(i);
         continue;
      }

      double current=(st.direction==1?SymbolInfoDouble(_Symbol,SYMBOL_BID)
                                     :SymbolInfoDouble(_Symbol,SYMBOL_ASK));
      double open=PositionGetDouble(POSITION_PRICE_OPEN);
      double currentTP=PositionGetDouble(POSITION_TP);
      bool hitTP1=(st.direction==1?current>=st.tp1:current<=st.tp1);

      if(!g_positions[i].tp1PartialClosed && hitTP1)
      {
         if(ClosePartialByTicket(st.ticket,st.initialVolume*0.50))
            g_positions[i].tp1PartialClosed=true;
         else
            Log("TP1 partial close failed; will retry. Ticket="+(string)st.ticket);
      }

      if(!PositionSelectByTicket(st.ticket)) { RemovePositionState(i); continue; }
      currentTP=PositionGetDouble(POSITION_TP);
      open=PositionGetDouble(POSITION_PRICE_OPEN);

      if(g_positions[i].tp1PartialClosed && !g_positions[i].tp1StopMoved)
      {
         if(g_trade.PositionModify(st.ticket,open,currentTP))
            g_positions[i].tp1StopMoved=true;
         else
            Log("TP1 stop-to-breakeven modification failed; will retry. Ticket="+(string)st.ticket);
      }

      if(!PositionSelectByTicket(st.ticket)) { RemovePositionState(i); continue; }
      current=(st.direction==1?SymbolInfoDouble(_Symbol,SYMBOL_BID)
                              :SymbolInfoDouble(_Symbol,SYMBOL_ASK));
      bool hitTP2=(st.direction==1?current>=st.tp2:current<=st.tp2);

      if(g_positions[i].tp1PartialClosed &&
         !g_positions[i].tp2PartialClosed && hitTP2)
      {
         if(ClosePartialByTicket(st.ticket,st.initialVolume*0.175))
            g_positions[i].tp2PartialClosed=true;
         else
            Log("TP2 partial close failed; will retry. Ticket="+(string)st.ticket);
      }

      if(!PositionSelectByTicket(st.ticket)) { RemovePositionState(i); continue; }
      currentTP=PositionGetDouble(POSITION_TP);

      if(g_positions[i].tp2PartialClosed && !g_positions[i].tp2StopMoved)
      {
         if(g_trade.PositionModify(st.ticket,st.tp1,currentTP))
            g_positions[i].tp2StopMoved=true;
         else
            Log("TP2 stop-to-TP1 modification failed; will retry. Ticket="+(string)st.ticket);
      }

      if(!PositionSelectByTicket(st.ticket)) { RemovePositionState(i); continue; }
      current=(st.direction==1?SymbolInfoDouble(_Symbol,SYMBOL_BID)
                              :SymbolInfoDouble(_Symbol,SYMBOL_ASK));
      bool hitTP3=(st.direction==1?current>=st.tp3:current<=st.tp3);
      if(hitTP3 && g_positions[i].tp2PartialClosed)
      {
         if(g_trade.PositionClose(st.ticket))
            RemovePositionState(i);
         else
            Log("TP3 full close failed; will retry. Ticket="+(string)st.ticket);
      }
   }
}

bool IsNewBar(const ENUM_TIMEFRAMES tf, datetime &lastBar)
{
   datetime t=iTime(_Symbol,tf,0);
   if(t==0 || t==lastBar) return false;
   lastBar=t;
   return true;
}

bool WarmUpRequiredTimeframes();

int OnInit()
{
   if(StringFind(_Symbol,"XAUUSD")<0)
   {
      Log("Attach this EA to an XAUUSD symbol. Current symbol: "+_Symbol);
      return INIT_FAILED;
   }
   if(InpGoldPip<=0.0 || InpStopBufferPips<=0 || InpLots<=0.0)
      return INIT_PARAMETERS_INCORRECT;

   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(InpDeviationPoints);

   if(!BuildAnnualAnchor())
   {
      Log("Initialization stopped: annual high / prior confirmed three-candle low could not be established.");
      return INIT_FAILED;
   }

   if(!WarmUpRequiredTimeframes())
   {
      Log("Initialization stopped: one or more enabled route timeframes do not have enough synchronized history.");
      return INIT_FAILED;
   }

   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Log("INFO: netting account detected; partial exits use opposite deals and independent simultaneous same-symbol positions remain unavailable.");

   if(!ExactPartialSplitsAvailable(NormalizeVolume(InpLots)))
   {
      if(InpStrictPartialVolumeSplits)
         Log("ENTRY BLOCKED until InpLots and symbol volume step allow exact 50%, 17.5% and 32.5% exits.");
      else
         Log("WARNING: strict split check is disabled; broker volume rounding can make staged exits differ from the strategy percentages.");
   }

   Log("EA v100.200 initialized. M30 confirmation path is excluded.");
   return INIT_SUCCEEDED;
}

bool WarmUpRequiredTimeframes()
{
   ENUM_TIMEFRAMES needed[9];
   int count=0;

   if(InpEnableDailyPath)
   {
      needed[count++]=PERIOD_D1;
      needed[count++]=PERIOD_H4;
      needed[count++]=PERIOD_H1;
   }
   if(InpEnableH4Path)
   {
      needed[count++]=PERIOD_H4;
      needed[count++]=PERIOD_H1;
      needed[count++]=PERIOD_M15;
   }
   if(InpEnableH1Path)
   {
      needed[count++]=PERIOD_H1;
      needed[count++]=PERIOD_M15;
      needed[count++]=PERIOD_M5;
   }

   for(int i=0;i<count;i++)
   {
      bool alreadyChecked=false;
      for(int j=0;j<i;j++)
         if(needed[j]==needed[i]) { alreadyChecked=true; break; }
      if(alreadyChecked) continue;

      MqlRates probe[];
      if(!LoadRates(needed[i],g_anchor.highTime,probe,1))
      {
         Log("Initialization stopped: required timeframe history is not synchronized for "+
             EnumToString(needed[i]));
         return false;
      }
      ExcludeFormingBar(needed[i],probe);
      if(ArraySize(probe)<1)
      {
         Log("Initialization stopped: no closed bars are available on "+EnumToString(needed[i]));
         return false;
      }
   }
   return true;
}

void OnTick()
{
   ManagePositions();

   if(InpEnableDailyPath && IsNewBar(PERIOD_H1,g_lastEntryBar[0]))
      BuildRouteSignal(0,PERIOD_D1,PERIOD_D1,PERIOD_H4,PERIOD_H1);

   if(InpEnableH4Path && IsNewBar(PERIOD_M15,g_lastEntryBar[1]))
      BuildRouteSignal(1,PERIOD_H4,PERIOD_H1,PERIOD_M15,PERIOD_M15);

   if(InpEnableH1Path && IsNewBar(PERIOD_M5,g_lastEntryBar[2]))
      BuildRouteSignal(2,PERIOD_H1,PERIOD_H1,PERIOD_M15,PERIOD_M5);
}

void OnDeinit(const int reason)
{
   Log("EA stopped. reason="+IntegerToString(reason));
}
