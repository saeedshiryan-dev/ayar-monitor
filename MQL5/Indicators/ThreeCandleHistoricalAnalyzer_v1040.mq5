//+------------------------------------------------------------------+
//| ThreeCandleHistoricalAnalyzer_v1040.mq5                           |
//| Sequential historical reconstruction from oldest loaded candle. |
//| Protected-level engine follows strategy document sections 1-5.    |
//+------------------------------------------------------------------+
#property strict
#property version "1.040"
#property description "Sequential three-candle protected market structure (D1/H4/H1)"
#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots 0

input int InpDailyHistoryBars=450; // 300..600
input int InpH4HistoryBars=2300;
input int InpH1HistoryBars=9000;
input bool InpAnalyzeD1=true;
input bool InpAnalyzeH4=true;
input bool InpAnalyzeH1=true;
input bool InpDrawReferenceLevels=true;
input bool InpDrawProtectedLevels=true;
input bool InpDrawPivotMarks=false;
input int InpRefreshSeconds=10;

string PREFIX="3CHA1040_";
bool g_ready=false;
datetime g_d1=0,g_h4=0,g_h1=0;

struct SLevel
{
   double price;
   datetime time;
   bool valid;
};
struct SEngine
{
   int trend;                 // 1 bullish, -1 bearish, 0 not initialized
   SLevel protectedHigh;
   SLevel protectedLow;
   SLevel referenceHigh;
   SLevel referenceLow;
   SLevel correctionExtreme;  // low in bull, high in bear
   bool threeCandleConfirmed;
   int chainCount;
   double previousBreakLevel;
   bool havePreviousBreak;
   int lastCountedBar;
};

bool Bull(const MqlRates &x){return x.close>x.open;}
bool Bear(const MqlRates &x){return x.close<x.open;}
bool Inside(const MqlRates &r[],int i)
{
   return i>0 && r[i].high<=r[i-1].high && r[i].low>=r[i-1].low;
}
void SetLevel(SLevel &x,double p,datetime t){x.price=p;x.time=t;x.valid=true;}
void ResetChain(SEngine &s){s.chainCount=0;s.havePreviousBreak=false;s.previousBreakLevel=0;}
void InitEngine(SEngine &s)
{
   s.trend=0;s.protectedHigh.valid=false;s.protectedLow.valid=false;
   s.referenceHigh.valid=false;s.referenceLow.valid=false;
   s.correctionExtreme.valid=false;s.threeCandleConfirmed=false;
   ResetChain(s);s.lastCountedBar=-1;
}
void TrackCorrection(SEngine &s,const MqlRates &x)
{
   if(s.trend==1)
   {
      if(!s.correctionExtreme.valid || x.low<s.correctionExtreme.price)
         SetLevel(s.correctionExtreme,x.low,x.time);
   }
   else if(s.trend==-1)
   {
      if(!s.correctionExtreme.valid || x.high>s.correctionExtreme.price)
         SetLevel(s.correctionExtreme,x.high,x.time);
   }
}
// The first non-inside candle seeds the initial directional hypothesis.
// This is only a historical seed; after initialization all changes are event-driven.
void Seed(SEngine &s,const MqlRates &x)
{
   if(Bull(x))
   {
      s.trend=1;SetLevel(s.referenceHigh,x.high,x.time);
      SetLevel(s.correctionExtreme,x.low,x.time);
   }
   else if(Bear(x))
   {
      s.trend=-1;SetLevel(s.referenceLow,x.low,x.time);
      SetLevel(s.correctionExtreme,x.high,x.time);
   }
}

// Count 3 consecutive valid wick breaks against the immediately preceding candle.
// Inside bars are skipped without incrementing or resetting. Any other candle that
// fails the break resets the chain. The reference candle itself is not counted.
bool CountThree(const MqlRates &r[],int i,SEngine &s)
{
   if(i<=0 || Inside(r,i))return false;
   bool valid=(s.trend==1 ? r[i].low<r[i-1].low : r[i].high>r[i-1].high);
   if(valid)
   {
      s.chainCount++;
      if(s.chainCount>=3){ResetChain(s);return true;}
   }
   else ResetChain(s);
   return false;
}

void ProcessBull(const MqlRates &r[],int i,SEngine &s)
{
   const MqlRates x=r[i];
   // Maintain the active high reference while the bullish impulse develops.
   bool newHighRef=false;
   if(!s.referenceHigh.valid || (Bull(x) && x.high>=s.referenceHigh.price))
   { SetLevel(s.referenceHigh,x.high,x.time);newHighRef=true; }
   else if(Bear(x) && x.high>s.referenceHigh.price)
   { SetLevel(s.referenceHigh,x.high,x.time);newHighRef=true; }
   if(newHighRef)
   {
      SetLevel(s.correctionExtreme,x.low,x.time);
      ResetChain(s);
   }
   else TrackCorrection(s,x);

   // Initial protected low: only a CLOSE above the reference high confirms it.
   if(!s.protectedLow.valid && s.referenceHigh.valid && x.close>s.referenceHigh.price)
   {
      SetLevel(s.protectedHigh,s.referenceHigh.price,s.referenceHigh.time);
      if(s.correctionExtreme.valid) s.protectedLow=s.correctionExtreme;
      s.threeCandleConfirmed=false;ResetChain(s);
      // The next three-candle process starts after this BOS.
      return;
   }

   if(!s.protectedLow.valid)return;

   // In bullish continuation, a close above protected high immediately protects
   // the correction low; the next protected high waits for the 3-candle process.
   if(s.protectedHigh.valid && x.close>s.protectedHigh.price)
   {
      SetLevel(s.protectedLow,s.correctionExtreme.price,s.correctionExtreme.time);
      s.threeCandleConfirmed=false;ResetChain(s);
      // New post-breakout reference starts from this bar.
      SetLevel(s.referenceHigh,x.high,x.time);
      SetLevel(s.correctionExtreme,x.low,x.time);
      return;
   }

   // Protected-low invalidation / relocation rules.
   if(x.low<s.protectedLow.price)
   {
      if(s.threeCandleConfirmed && x.close<s.protectedLow.price)
      {
         // MSS: flip to bearish. The current candle starts the new protected high.
         s.trend=-1;SetLevel(s.protectedHigh,x.high,x.time);
         SetLevel(s.referenceLow,x.low,x.time);
         SetLevel(s.correctionExtreme,x.high,x.time);
         s.threeCandleConfirmed=false;ResetChain(s);
         return;
      }
      SetLevel(s.protectedLow,x.low,x.time);
   }

   // Track a new high reference and count the 3-candle pullback after BOS.
   if(Bull(x) && (!s.referenceHigh.valid || x.high>=s.referenceHigh.price))
      SetLevel(s.referenceHigh,x.high,x.time);
   if(CountThree(r,i,s))
   {
      SetLevel(s.protectedHigh,s.referenceHigh.price,s.referenceHigh.time);
      s.threeCandleConfirmed=true;
   }
}
void ProcessBear(const MqlRates &r[],int i,SEngine &s)
{
   const MqlRates x=r[i];
   bool newLowRef=false;
   if(!s.referenceLow.valid || (Bear(x) && x.low<=s.referenceLow.price))
   { SetLevel(s.referenceLow,x.low,x.time);newLowRef=true; }
   else if(Bull(x) && x.low<s.referenceLow.price)
   { SetLevel(s.referenceLow,x.low,x.time);newLowRef=true; }
   if(newLowRef)
   {
      SetLevel(s.correctionExtreme,x.high,x.time);
      ResetChain(s);
   }
   else TrackCorrection(s,x);

   if(!s.protectedHigh.valid && s.referenceLow.valid && x.close<s.referenceLow.price)
   {
      SetLevel(s.protectedLow,s.referenceLow.price,s.referenceLow.time);
      if(s.correctionExtreme.valid)s.protectedHigh=s.correctionExtreme;
      s.threeCandleConfirmed=false;ResetChain(s);
      return;
   }
   if(!s.protectedHigh.valid)return;

   if(s.protectedLow.valid && x.close<s.protectedLow.price)
   {
      SetLevel(s.protectedHigh,s.correctionExtreme.price,s.correctionExtreme.time);
      s.threeCandleConfirmed=false;ResetChain(s);
      SetLevel(s.referenceLow,x.low,x.time);
      SetLevel(s.correctionExtreme,x.high,x.time);
      return;
   }

   if(x.high>s.protectedHigh.price)
   {
      if(s.threeCandleConfirmed && x.close>s.protectedHigh.price)
      {
         s.trend=1;SetLevel(s.protectedLow,x.low,x.time);
         SetLevel(s.referenceHigh,x.high,x.time);
         SetLevel(s.correctionExtreme,x.low,x.time);
         s.threeCandleConfirmed=false;ResetChain(s);
         return;
      }
      SetLevel(s.protectedHigh,x.high,x.time);
   }

   bool newHighAfterBreak=(Bull(x) && (!s.referenceHigh.valid || x.high>=s.referenceHigh.price));
   if(newHighAfterBreak)
   {
      SetLevel(s.referenceHigh,x.high,x.time);
      SetLevel(s.correctionExtreme,x.low,x.time);
      ResetChain(s);
   }
   if(!newHighAfterBreak && CountThree(r,i,s))
   {
      SetLevel(s.protectedLow,s.referenceLow.price,s.referenceLow.time);
      s.threeCandleConfirmed=true;
   }
}

void DrawLine(string name,datetime t1,double price,datetime t2,color clr,
              ENUM_LINE_STYLE style,int width)
{
   if(t1<=0 || t2<=t1)return;
   if(ObjectCreate(0,name,OBJ_TREND,0,t1,price,t2,price))
   {
      ObjectSetInteger(0,name,OBJPROP_RAY_RIGHT,false);
      ObjectSetInteger(0,name,OBJPROP_COLOR,clr);
      ObjectSetInteger(0,name,OBJPROP_STYLE,style);
      ObjectSetInteger(0,name,OBJPROP_WIDTH,width);
      ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
   }
}
void DrawMarker(string name,datetime t,double price,color clr,int arrow)
{
   if(ObjectCreate(0,name,OBJ_ARROW,0,t,price))
   {
      ObjectSetInteger(0,name,OBJPROP_ARROWCODE,arrow);
      ObjectSetInteger(0,name,OBJPROP_COLOR,clr);
      ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
      ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   }
}
void DeleteObjects()
{
   for(int i=ObjectsTotal(0,0,-1)-1;i>=0;i--)
   {
      string n=ObjectName(0,i,0,-1);
      if(StringFind(n,PREFIX)==0)ObjectDelete(0,n);
   }
}
void AnalyzeTF(ENUM_TIMEFRAMES tf,int requested)
{
   MqlRates r[];ArraySetAsSeries(r,false);ResetLastError();
   int n=CopyRates(_Symbol,tf,0,requested,r);
   if(n<30){Print("[3CHA1040] insufficient history ",EnumToString(tf)," err=",GetLastError());return;}
   ArraySetAsSeries(r,false);
   if(r[n-1].time==iTime(_Symbol,tf,0))n--; // exclude forming candle
   if(n<30)return;

   SEngine s;InitEngine(s);
   // Replay every closed candle from oldest to newest; never seed from latest pivots.
   for(int i=0;i<n;i++)
   {
      if(s.trend==0)
      {
         if(Inside(r,i))continue;
         Seed(s,r[i]);continue;
      }
      if(s.trend==1)ProcessBull(r,i,s);
      else ProcessBear(r,i,s);
   }

   datetime end=r[n-1].time+PeriodSeconds(tf);
   string tfkey=EnumToString(tf);
   if(InpDrawProtectedLevels)
   {
      if(s.protectedHigh.valid)
         DrawLine(PREFIX+tfkey+"_PROTECTED_HIGH",s.protectedHigh.time,s.protectedHigh.price,end,clrMagenta,STYLE_SOLID,3);
      if(s.protectedLow.valid)
         DrawLine(PREFIX+tfkey+"_PROTECTED_LOW",s.protectedLow.time,s.protectedLow.price,end,clrGold,STYLE_SOLID,3);
   }
   if(InpDrawReferenceLevels)
   {
      if(s.referenceHigh.valid)
         DrawLine(PREFIX+tfkey+"_REFERENCE_HIGH",s.referenceHigh.time,s.referenceHigh.price,end,clrDodgerBlue,STYLE_DASH,1);
      if(s.referenceLow.valid)
         DrawLine(PREFIX+tfkey+"_REFERENCE_LOW",s.referenceLow.time,s.referenceLow.price,end,clrOrange,STYLE_DASH,1);
   }
   if(InpDrawPivotMarks && s.protectedHigh.valid)
      DrawMarker(PREFIX+tfkey+"_PH_MARK",s.protectedHigh.time,s.protectedHigh.price,clrMagenta,234);
   if(InpDrawPivotMarks && s.protectedLow.valid)
      DrawMarker(PREFIX+tfkey+"_PL_MARK",s.protectedLow.time,s.protectedLow.price,clrGold,233);

   Print("[3CHA1040] ",tfkey," replayBars=",n," trend=",
      (s.trend>0?"BULL":(s.trend<0?"BEAR":"UNINITIALIZED")),
      " PH=", (s.protectedHigh.valid?DoubleToString(s.protectedHigh.price,_Digits):"n/a"),
      " PL=", (s.protectedLow.valid?DoubleToString(s.protectedLow.price,_Digits):"n/a"),
      " threeCandleConfirmed=",(s.threeCandleConfirmed?"true":"false"));
}
void RefreshAll()
{
   if(InpAnalyzeD1)AnalyzeTF(PERIOD_D1,MathMax(300,MathMin(600,InpDailyHistoryBars)));
   if(InpAnalyzeH4)AnalyzeTF(PERIOD_H4,InpH4HistoryBars);
   if(InpAnalyzeH1)AnalyzeTF(PERIOD_H1,InpH1HistoryBars);
   ChartRedraw(0);
}
int OnInit()
{
   if(InpDailyHistoryBars<300 || InpDailyHistoryBars>600)return INIT_PARAMETERS_INCORRECT;
   PREFIX=PREFIX+(string)ChartID()+"_";
   DeleteObjects();RefreshAll();
   g_d1=iTime(_Symbol,PERIOD_D1,0);g_h4=iTime(_Symbol,PERIOD_H4,0);g_h1=iTime(_Symbol,PERIOD_H1,0);
   if(InpRefreshSeconds>0)EventSetTimer(InpRefreshSeconds);
   g_ready=true;return INIT_SUCCEEDED;
}
void OnTimer()
{
   if(!g_ready)return;
   datetime d=iTime(_Symbol,PERIOD_D1,0),h4=iTime(_Symbol,PERIOD_H4,0),h1=iTime(_Symbol,PERIOD_H1,0);
   if(d!=g_d1 || h4!=g_h4 || h1!=g_h1)
   {DeleteObjects();RefreshAll();g_d1=d;g_h4=h4;g_h1=h1;}
}
int OnCalculate(const int rates_total,const int prev_calculated,const datetime &time[],
 const double &open[],const double &high[],const double &low[],const double &close[],
 const long &tick_volume[],const long &volume[],const int &spread[]){return rates_total;}
void OnDeinit(const int reason){EventKillTimer();}
