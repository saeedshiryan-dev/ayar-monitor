//+------------------------------------------------------------------+
//| ThreeCandleHistoricalAnalyzer.mq5                                |
//| Independent visual historical structure analyzer.                 |
//| Analysis only: this indicator never sends trading orders.         |
//+------------------------------------------------------------------+
#property strict
#property version   "1.000"
#property description "Visualizes confirmed three-candle swing levels from D1, H4 and H1 history."

#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots   0

input int InpDailyHistoryBars = 450;       // Must be 300..600 daily bars
input int InpH4HistoryBars    = 1800;      // Historical H4 context
input int InpH1HistoryBars    = 3600;      // Historical H1 context
input bool InpAnalyzeD1       = true;
input bool InpAnalyzeH4       = true;
input bool InpAnalyzeH1       = true;
input bool InpDrawLevels      = true;
input bool InpDrawPivotMarks  = true;
input bool InpDrawTrendState  = true;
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

void DrawPivot(const ENUM_TIMEFRAMES tf,const SPivot &p)
{
   string tfName=EnumToString(tf);
   string key=PREFIX+tfName+"_"+(p.isHigh?"H_":"L_")+(string)p.pivotTime;
   color clr=(tf==PERIOD_D1?clrDodgerBlue:(tf==PERIOD_H4?clrOrange:clrMediumSeaGreen));

   if(InpDrawPivotMarks)
   {
      if(ObjectFind(0,key+"_mark")<0)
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
   }

   if(InpDrawLevels)
   {
      string line=key+"_level";
      if(ObjectFind(0,line)<0)
      {
         datetime t2=p.pivotTime+PeriodSeconds(tf);
         if(ObjectCreate(0,line,OBJ_TREND,0,p.pivotTime,p.price,t2,p.price))
         {
            ObjectSetInteger(0,line,OBJPROP_RAY_RIGHT,true);
            ObjectSetInteger(0,line,OBJPROP_COLOR,clr);
            ObjectSetInteger(0,line,OBJPROP_STYLE,p.isHigh?STYLE_DASH:STYLE_DOT);
            ObjectSetInteger(0,line,OBJPROP_WIDTH,1);
            ObjectSetInteger(0,line,OBJPROP_SELECTABLE,false);
            ObjectSetInteger(0,line,OBJPROP_HIDDEN,true);
         }
      }
   }
}

void DrawTrendSegment(const ENUM_TIMEFRAMES tf,const int direction,
                      const datetime startTime,const datetime endTime,
                      const double priceStart,const double priceEnd,const int segmentNo)
{
   if(!InpDrawTrendState || direction==0 || endTime<=startTime) return;
   string key=PREFIX+EnumToString(tf)+"_TREND_"+(string)segmentNo;
   color clr=(direction>0?clrLimeGreen:clrTomato);
   if(ObjectFind(0,key)>=0) ObjectDelete(0,key);
   if(ObjectCreate(0,key,OBJ_TREND,0,startTime,priceStart,endTime,priceEnd))
   {
      ObjectSetInteger(0,key,OBJPROP_RAY_RIGHT,false);
      ObjectSetInteger(0,key,OBJPROP_COLOR,clr);
      ObjectSetInteger(0,key,OBJPROP_WIDTH,2);
      ObjectSetInteger(0,key,OBJPROP_STYLE,STYLE_SOLID);
      ObjectSetInteger(0,key,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,key,OBJPROP_HIDDEN,true);
   }
}

// Confirm a pivot only after three qualifying wick-break candles have closed.
// Inside bars are ignored, and the reference extreme resets when extended.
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
      else if(rates[i].high>rates[highRef].high)
      {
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
            p.confirmedAt=rates[i].time;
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
      else if(rates[i].low<rates[lowRef].low)
      {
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
            p.confirmedAt=rates[i].time;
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

   int drawStart=MathMax(0,nP-InpMaxObjects);
   for(int p=drawStart;p<nP;p++)
      DrawPivot(tf,pivots[p]);

   // Basic contextual trend visualization: after confirmed swing points
   // become known, track closes breaking the latest known opposite pivot.
   double lastHigh=0,lastLow=0;
   datetime highKnown=0,lowKnown=0;
   int direction=0,segment=0;
   datetime segmentStart=0;
   double segmentPrice=0;

   int pivotCursor=0;
   for(int i=0;i<copied;i++)
   {
      while(pivotCursor<nP && pivots[pivotCursor].confirmedAt<=rates[i].time)
      {
         if(pivots[pivotCursor].isHigh)
         {
            lastHigh=pivots[pivotCursor].price;
            highKnown=pivots[pivotCursor].confirmedAt;
         }
         else
         {
            lastLow=pivots[pivotCursor].price;
            lowKnown=pivots[pivotCursor].confirmedAt;
         }
         pivotCursor++;
      }

      int nextDirection=direction;
      if(lastHigh>0 && highKnown>0 && rates[i].close>lastHigh)
         nextDirection=1;
      else if(lastLow>0 && lowKnown>0 && rates[i].close<lastLow)
         nextDirection=-1;

      if(nextDirection!=direction && nextDirection!=0)
      {
         if(direction!=0)
            DrawTrendSegment(tf,direction,segmentStart,rates[i].time,
                             segmentPrice,rates[i].close,segment);
         direction=nextDirection;
         segment++;
         segmentStart=rates[i].time;
         segmentPrice=rates[i].close;
      }
   }

   if(direction!=0 && segmentStart>0 && copied>0)
      DrawTrendSegment(tf,direction,segmentStart,rates[copied-1].time,
                       segmentPrice,rates[copied-1].close,segment);

   Print("[3CHA] ",EnumToString(tf)," analyzed bars=",copied,
         " confirmed pivots=",nP);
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
   if(InpDailyHistoryBars<300 || InpDailyHistoryBars>600 || InpMaxObjects<1)
   {
      Print("[3CHA] Daily history input must be between 300 and 600 bars, and MaxObjects must be positive.");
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
