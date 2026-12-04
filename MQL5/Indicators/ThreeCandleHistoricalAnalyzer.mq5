//+------------------------------------------------------------------+
//| ThreeCandleHistoricalAnalyzer.mq5                                |
//| Independent visual historical structure analyzer.                 |
//| Analysis only: this indicator never sends trading orders.         |
//+------------------------------------------------------------------+
#property strict
#property version   "001.010"
#property description "Displays confirmed three-candle levels and protected market structure on D1, H4 and H1."

#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots   0

input int InpDailyHistoryBars = 450;       // Must be 300..600 daily bars
input int InpH4HistoryBars    = 2300;      // About one year of H4 history
input int InpH1HistoryBars    = 9000;      // About one year of H1 history
input bool InpAnalyzeD1       = true;
input bool InpAnalyzeH4       = true;
input bool InpAnalyzeH1       = true;
input bool InpDrawLevels      = true;
input bool InpDrawPivotMarks  = false;    // Off by default to reduce chart clutter
input bool InpDrawTrendState  = true;
input int InpMaxLevelsPerSide = 3;         // Latest highs and lows per timeframe
input int InpMaxTrendSegments = 4;         // Latest protected-level segments per timeframe
input int InpRefreshSeconds   = 10;
input int InpMaxObjects       = 2500;

string PREFIX = "3CHA_";
datetime g_lastD1=0, g_lastH4=0, g_lastH1=0;
bool g_initialized=false;

struct SPivot
{
   bool isHigh;
   double price;
   datetime pivotTime;
   datetime confirmedAt;
   int confirmIndex;
};

struct SProtectedSegment
{
   int direction;
   double level;
   datetime startTime;
   datetime endTime;
};

bool IsBull(const MqlRates &b) { return b.close>b.open; }
bool IsBear(const MqlRates &b) { return b.close<b.open; }

bool IsInside(const MqlRates &rates[], const int i)
{
   if(i<=0) return false;
   return rates[i].high<=rates[i-1].high && rates[i].low>=rates[i-1].low;
}

void DeleteAnalyzerObjects()
{
   int total=ObjectsTotal(0,0,-1);
   for(int i=total-1;i>=0;i--)
   {
      string name=ObjectName(0,i,0,-1);
      if(StringFind(name,PREFIX)==0)
         ObjectDelete(0,name);
   }
}

datetime GetLevelEndTime(const ENUM_TIMEFRAMES tf,const MqlRates &rates[],const int copied,const SPivot &p)
{
   // A structural level remains active until a candle CLOSES beyond it.
   // Wick-only penetration does not terminate the line.
   for(int i=p.confirmIndex+1;i<copied;i++)
   {
      if(p.isHigh && rates[i].close>p.price) return rates[i].time+PeriodSeconds(tf);
      if(!p.isHigh && rates[i].close<p.price) return rates[i].time+PeriodSeconds(tf);
   }
   return rates[copied-1].time+PeriodSeconds(tf);
}

void DrawPivot(const ENUM_TIMEFRAMES tf,const SPivot &p,const datetime endTime)
{
   string tfName=EnumToString(tf);
   string key=PREFIX+tfName+"_"+(p.isHigh?"H_":"L_")+(string)p.pivotTime;
   color clr=(tf==PERIOD_D1?clrDodgerBlue:(tf==PERIOD_H4?clrOrange:clrMediumSeaGreen));

   if(InpDrawPivotMarks && ObjectFind(0,key+"_mark")<0)
   {
      if(ObjectCreate(0,key+"_mark",OBJ_ARROW,0,p.pivotTime,p.price))
      {
         ObjectSetInteger(0,key+"_mark",OBJPROP_ARROWCODE,p.isHigh?234:233);
         ObjectSetInteger(0,key+"_mark",OBJPROP_COLOR,clr);
         ObjectSetInteger(0,key+"_mark",OBJPROP_WIDTH,1);
         ObjectSetInteger(0,key+"_mark",OBJPROP_SELECTABLE,false);
         ObjectSetInteger(0,key+"_mark",OBJPROP_HIDDEN,true);
      }
   }

   if(InpDrawLevels && endTime>p.pivotTime)
   {
      string line=key+"_level";
      if(ObjectFind(0,line)<0 &&
         ObjectCreate(0,line,OBJ_TREND,0,p.pivotTime,p.price,endTime,p.price))
      {
         ObjectSetInteger(0,line,OBJPROP_RAY_RIGHT,false);
         ObjectSetInteger(0,line,OBJPROP_COLOR,clr);
         ObjectSetInteger(0,line,OBJPROP_STYLE,p.isHigh?STYLE_DASH:STYLE_DOT);
         ObjectSetInteger(0,line,OBJPROP_WIDTH,1);
         ObjectSetInteger(0,line,OBJPROP_SELECTABLE,false);
         ObjectSetInteger(0,line,OBJPROP_HIDDEN,true);
      }
   }
}

void DrawRecentPivots(const ENUM_TIMEFRAMES tf,const MqlRates &rates[],
                      const int copied,const SPivot &pivots[])
{
   int highsLeft=InpMaxLevelsPerSide;
   int lowsLeft=InpMaxLevelsPerSide;
   for(int i=ArraySize(pivots)-1;i>=0;i--)
   {
      if(pivots[i].isHigh)
      {
         if(highsLeft<=0) continue;
         highsLeft--;
      }
      else
      {
         if(lowsLeft<=0) continue;
         lowsLeft--;
      }

      DrawPivot(tf,pivots[i],GetLevelEndTime(tf,rates,copied,pivots[i]));
      if(highsLeft<=0 && lowsLeft<=0) break;
   }
}

void StartProtectedSegment(SProtectedSegment &segments[],const int direction,
                           const double level,const datetime startTime)
{
   int n=ArraySize(segments);
   if(n>0)
   {
      if(segments[n-1].startTime==startTime)
      {
         segments[n-1].direction=direction;
         segments[n-1].level=level;
         return;
      }
      segments[n-1].endTime=startTime;
   }

   SProtectedSegment item;
   item.direction=direction;
   item.level=level;
   item.startTime=startTime;
   item.endTime=startTime;
   ArrayResize(segments,n+1);
   segments[n]=item;
}

void DrawProtectedSegments(const ENUM_TIMEFRAMES tf,const SProtectedSegment &segments[])
{
   int total=ArraySize(segments);
   int first=MathMax(0,total-InpMaxTrendSegments);
   for(int i=first;i<total;i++)
   {
      if(segments[i].endTime<=segments[i].startTime) continue;
      string key=PREFIX+EnumToString(tf)+"_PROTECTED_"+(string)i;
      color clr=(segments[i].direction>0?clrLimeGreen:clrTomato);
      if(ObjectCreate(0,key,OBJ_TREND,0,segments[i].startTime,segments[i].level,
                      segments[i].endTime,segments[i].level))
      {
         ObjectSetInteger(0,key,OBJPROP_RAY_RIGHT,false);
         ObjectSetInteger(0,key,OBJPROP_COLOR,clr);
         ObjectSetInteger(0,key,OBJPROP_WIDTH,2);
         ObjectSetInteger(0,key,OBJPROP_STYLE,STYLE_SOLID);
         ObjectSetInteger(0,key,OBJPROP_SELECTABLE,false);
         ObjectSetInteger(0,key,OBJPROP_HIDDEN,true);
      }
   }
}

// Confirm a pivot only after three qualifying wick-break candles have closed.
// Inside bars are ignored, and the reference extreme resets when extended.
bool BuildProtectedSegments(const ENUM_TIMEFRAMES tf,const MqlRates &rates[],const int copied,
                            const SPivot &pivots[],SProtectedSegment &segments[],
                            int &currentDirection,double &currentProtected);

void AnalyzeTimeframe(const ENUM_TIMEFRAMES tf,const int requestedBars)
{
   if(requestedBars<10) return;

   MqlRates rates[];
   ArraySetAsSeries(rates,false);
   ResetLastError();
   int copied=CopyRates(_Symbol,tf,0,requestedBars,rates);
   if(copied<10)
   {
      Print("[3CHA] Insufficient history for ",EnumToString(tf),
            ": CopyRates=",copied," error=",GetLastError());
      return;
   }
   ArraySetAsSeries(rates,false);

   // Exclude the currently forming candle to avoid premature confirmation.
   datetime forming=iTime(_Symbol,tf,0);
   if(copied>0 && rates[copied-1].time==forming)
      copied--;
   if(copied<10) return;

   SPivot pivots[];
   ArrayResize(pivots,0);

   int highRef=-1,lowRef=-1;
   int downCount=0,upCount=0;

   for(int i=0;i<copied;i++)
   {
      // High pivot candidate: bullish reference candle; confirm after
      // three valid candles wick below the immediately previous low.
      if(highRef<0)
      {
         if(IsBull(rates[i])) highRef=i;
      }
      else if(rates[i].high>rates[highRef].high && IsBear(rates[i]))
      {
         // Higher wick + bearish close replaces the high reference candle.
         highRef=i;
         downCount=0;
      }
      else if(!IsInside(rates,i) && i>0 && rates[i].low<rates[i-1].low)
      {
         downCount++;
         if(downCount>=3)
         {
            SPivot p;
            p.isHigh=true;
            p.price=rates[highRef].high;
            p.pivotTime=rates[highRef].time;
            p.confirmedAt=rates[i].time+PeriodSeconds(tf);
            p.confirmIndex=i;
            int n=ArraySize(pivots);
            ArrayResize(pivots,n+1);
            pivots[n]=p;
            highRef=-1;
            downCount=0;
         }
      }

      // Low pivot candidate: bearish reference candle; confirm after
      // three valid candles wick above the immediately previous high.
      if(lowRef<0)
      {
         if(IsBear(rates[i])) lowRef=i;
      }
      else if(rates[i].low<rates[lowRef].low && IsBull(rates[i]))
      {
         // Lower wick + bullish close replaces the low reference candle.
         lowRef=i;
         upCount=0;
      }
      else if(!IsInside(rates,i) && i>0 && rates[i].high>rates[i-1].high)
      {
         upCount++;
         if(upCount>=3)
         {
            SPivot p;
            p.isHigh=false;
            p.price=rates[lowRef].low;
            p.pivotTime=rates[lowRef].time;
            p.confirmedAt=rates[i].time+PeriodSeconds(tf);
            p.confirmIndex=i;
            int n=ArraySize(pivots);
            ArrayResize(pivots,n+1);
            pivots[n]=p;
            lowRef=-1;
            upCount=0;
         }
      }
   }

   // Sort pivots by confirmation timestamp so structure state is causal.
   int nP=ArraySize(pivots);
   for(int a=0;a<nP-1;a++)
      for(int b=a+1;b<nP;b++)
         if(pivots[b].confirmedAt<pivots[a].confirmedAt)
         {
            SPivot temp=pivots[a];
            pivots[a]=pivots[b];
            pivots[b]=temp;
         }

   DrawRecentPivots(tf,rates,copied,pivots);

   if(InpDrawTrendState)
   {
      SProtectedSegment segments[];
      int currentDirection=0;
      double currentProtected=0.0;
      if(BuildProtectedSegments(tf,rates,copied,pivots,segments,
                                currentDirection,currentProtected))
      {
         DrawProtectedSegments(tf,segments);
         Print("[3CHA] ",EnumToString(tf),
               " structural trend=",(currentDirection>0?"BULLISH":"BEARISH"),
               " protected level=",DoubleToString(currentProtected,_Digits),
               " segments=",ArraySize(segments));
      }
      else
      {
         Print("[3CHA] ",EnumToString(tf),
               " protected trend not drawn: annual anchor or prior confirmed swing low unavailable.");
      }
   }

   Print("[3CHA] ",EnumToString(tf)," analyzed bars=",copied,
         " confirmed pivots=",nP);
}

int IndexAtOrAfter(const MqlRates &rates[],const int copied,const datetime when)
{
   for(int i=0;i<copied;i++)
      if(rates[i].time>=when) return i;
   return -1;
}

bool BuildProtectedSegments(const ENUM_TIMEFRAMES tf,const MqlRates &rates[],const int copied,
                            const SPivot &pivots[],SProtectedSegment &segments[],
                            int &currentDirection,double &currentProtected)
{
   ArrayResize(segments,0);
   currentDirection=0;
   currentProtected=0.0;
   if(copied<100) return false;

   datetime annualStart=rates[copied-1].time-365*86400;
   if(rates[0].time>annualStart+7*86400) return false;

   int highIndex=-1;
   double annualHigh=-DBL_MAX;
   for(int i=0;i<copied;i++)
   {
      if(rates[i].time<annualStart) continue;
      if(rates[i].high>annualHigh)
      {
         annualHigh=rates[i].high;
         highIndex=i;
      }
   }
   if(highIndex<0) return false;

   int anchorLow=-1;
   for(int p=0;p<ArraySize(pivots);p++)
   {
      if(pivots[p].isHigh || pivots[p].confirmIndex>=highIndex) continue;
      if(anchorLow<0 || pivots[p].confirmIndex>pivots[anchorLow].confirmIndex)
         anchorLow=p;
   }
   if(anchorLow<0) return false;

   int direction=1;
   bool structureConfirmed=true;
   double swingHigh=annualHigh;
   double swingLow=pivots[anchorLow].price;
   double protectedLevel=swingLow;
   double correctionExtreme=DBL_MAX;
   bool trackingCorrection=true;

   StartProtectedSegment(segments,direction,protectedLevel,rates[highIndex].time+PeriodSeconds(tf));

   int pivotCursor=0;
   while(pivotCursor<ArraySize(pivots) && pivots[pivotCursor].confirmIndex<=highIndex)
      pivotCursor++;

   for(int i=highIndex+1;i<copied;i++)
   {
      while(pivotCursor<ArraySize(pivots) && pivots[pivotCursor].confirmIndex<=i)
      {
         SPivot p=pivots[pivotCursor];
         if(p.isHigh)
         {
            swingHigh=p.price;
            if(direction==1)
            {
               structureConfirmed=true;
               correctionExtreme=DBL_MAX;
               int start=IndexAtOrAfter(rates,copied,p.pivotTime);
               if(start<0) start=i;
               for(int k=MathMax(0,start);k<=i;k++)
                  correctionExtreme=MathMin(correctionExtreme,rates[k].low);
               trackingCorrection=true;
            }
         }
         else
         {
            swingLow=p.price;
            if(direction==-1)
            {
               structureConfirmed=true;
               correctionExtreme=-DBL_MAX;
               int start=IndexAtOrAfter(rates,copied,p.pivotTime);
               if(start<0) start=i;
               for(int k=MathMax(0,start);k<=i;k++)
                  correctionExtreme=MathMax(correctionExtreme,rates[k].high);
               trackingCorrection=true;
            }
         }
         pivotCursor++;
      }

      if(direction==1)
      {
         if(trackingCorrection)
            correctionExtreme=MathMin(correctionExtreme,rates[i].low);

         if(trackingCorrection && rates[i].close>swingHigh)
         {
            protectedLevel=correctionExtreme;
            trackingCorrection=false;
            StartProtectedSegment(segments,direction,protectedLevel,rates[i].time+PeriodSeconds(tf));
         }

         if(rates[i].low<protectedLevel)
         {
            if(structureConfirmed && rates[i].close<protectedLevel)
            {
               direction=-1;
               protectedLevel=swingHigh;
               structureConfirmed=false;
               correctionExtreme=rates[i].high;
               trackingCorrection=true;
               StartProtectedSegment(segments,direction,protectedLevel,rates[i].time+PeriodSeconds(tf));
            }
            else
            {
               protectedLevel=rates[i].low;
               StartProtectedSegment(segments,direction,protectedLevel,rates[i].time+PeriodSeconds(tf));
            }
         }
      }
      else
      {
         if(trackingCorrection)
            correctionExtreme=MathMax(correctionExtreme,rates[i].high);

         if(trackingCorrection && rates[i].close<swingLow)
         {
            protectedLevel=correctionExtreme;
            trackingCorrection=false;
            StartProtectedSegment(segments,direction,protectedLevel,rates[i].time+PeriodSeconds(tf));
         }

         if(rates[i].high>protectedLevel)
         {
            if(structureConfirmed && rates[i].close>protectedLevel)
            {
               direction=1;
               protectedLevel=swingLow;
               structureConfirmed=false;
               correctionExtreme=rates[i].low;
               trackingCorrection=true;
               StartProtectedSegment(segments,direction,protectedLevel,rates[i].time+PeriodSeconds(tf));
            }
            else
            {
               protectedLevel=rates[i].high;
               StartProtectedSegment(segments,direction,protectedLevel,rates[i].time+PeriodSeconds(tf));
            }
         }
      }
   }

   if(ArraySize(segments)>0)
      segments[ArraySize(segments)-1].endTime=rates[copied-1].time+PeriodSeconds(tf);

   currentDirection=direction;
   currentProtected=protectedLevel;
   return true;
}

void RefreshAnalysis()
{
   if(InpAnalyzeD1) AnalyzeTimeframe(PERIOD_D1,MathMax(300,MathMin(600,InpDailyHistoryBars)));
   if(InpAnalyzeH4) AnalyzeTimeframe(PERIOD_H4,InpH4HistoryBars);
   if(InpAnalyzeH1) AnalyzeTimeframe(PERIOD_H1,InpH1HistoryBars);
   ChartRedraw(0);
}

int OnInit()
{
   if(InpDailyHistoryBars<300 || InpDailyHistoryBars>600 ||
      InpMaxObjects<1 || InpMaxLevelsPerSide<1 || InpMaxTrendSegments<1)
   {
      Print("[3CHA] Daily history must be 300..600 bars; object, level and trend limits must be positive.");
      return INIT_PARAMETERS_INCORRECT;
   }
   PREFIX=PREFIX+(string)ChartID()+"_";
   DeleteAnalyzerObjects();
   RefreshAnalysis();
   g_lastD1=iTime(_Symbol,PERIOD_D1,0);
   g_lastH4=iTime(_Symbol,PERIOD_H4,0);
   g_lastH1=iTime(_Symbol,PERIOD_H1,0);
   if(InpRefreshSeconds>0) EventSetTimer(InpRefreshSeconds);
   g_initialized=true;
   return INIT_SUCCEEDED;
}

void OnTimer()
{
   if(!g_initialized) return;
   datetime d=iTime(_Symbol,PERIOD_D1,0);
   datetime h4=iTime(_Symbol,PERIOD_H4,0);
   datetime h1=iTime(_Symbol,PERIOD_H1,0);
   if(d!=g_lastD1 || h4!=g_lastH4 || h1!=g_lastH1)
   {
      // Rebuild visible historical context when a timeframe bar changes.
      DeleteAnalyzerObjects();
      RefreshAnalysis();
      g_lastD1=d; g_lastH4=h4; g_lastH1=h1;
   }
}

int OnCalculate(const int rates_total,const int prev_calculated,
                const datetime &time[],const double &open[],
                const double &high[],const double &low[],const double &close[],
                const long &tick_volume[],const long &volume[],const int &spread[])
{
   return rates_total;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   // Keep drawings on chart after indicator removal so the user can inspect
   // or manually delete them. They are namespaced by this chart instance.
}
