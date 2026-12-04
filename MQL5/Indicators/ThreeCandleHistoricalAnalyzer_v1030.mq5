//+------------------------------------------------------------------+
//| ThreeCandleHistoricalAnalyzer_v1030.mq5                           |
//| Rules: docs/strategy/gold4-market-structure-fa.md                 |
//| Analysis only. No trade execution.                                |
//+------------------------------------------------------------------+
#property strict
#property version "1.030"
#property description "Three-candle market structure analyzer (D1/H4/H1)"
#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots 0

input int InpDailyHistoryBars=450; // allowed 300..600
input int InpH4HistoryBars=2300;
input int InpH1HistoryBars=9000;
input bool InpAnalyzeD1=true;
input bool InpAnalyzeH4=true;
input bool InpAnalyzeH1=true;
input bool InpDrawPivotLevels=true;
input bool InpDrawProtectedLevels=true;
input bool InpDrawPivotMarks=false;
input int InpMaxPivotsPerSide=12;
input int InpRefreshSeconds=10;

string PREFIX="3CHA1030_";
bool g_ready=false;
datetime g_d1=0,g_h4=0,g_h1=0;

struct SPivot
{
   bool isHigh;
   double price;
   datetime pivotTime;
   int confirmIndex;
   datetime confirmTime;
};

struct SMarket
{
   int trend; // 1 bullish, -1 bearish
   double ph,pl;
   datetime phTime,plTime;
   bool havePH,havePL;
   bool threeCandleConfirmed;
};

bool IsBull(const MqlRates &x){return x.close>x.open;}
bool IsBear(const MqlRates &x){return x.close<x.open;}
bool IsInside(const MqlRates &r[],int i)
{
   return (i>0 && r[i].high<=r[i-1].high && r[i].low>=r[i-1].low);
}
void AddPivot(SPivot &a[],bool high,double price,datetime pt,int ci,datetime ct)
{
   SPivot p;p.isHigh=high;p.price=price;p.pivotTime=pt;p.confirmIndex=ci;p.confirmTime=ct;
   int n=ArraySize(a);ArrayResize(a,n+1);a[n]=p;
}

// A high is confirmed after three valid sequential lower-low wick breaks
// from the active high reference. A low is the exact mirror.
// Inside bars are ignored entirely: they neither count nor reset the chain.
// Any other non-qualifying candle resets the current chain.
// Every break is measured against the immediately preceding candle.
void BuildPivots(const ENUM_TIMEFRAMES tf,const MqlRates &r[],int n,SPivot &out[])
{
   ArrayResize(out,0);
   int highRef=-1,lowRef=-1;
   int downCount=0,upCount=0;
   for(int i=0;i<n;i++)
   {
      if(i==0 || IsInside(r,i)) continue;
      bool newHighReference=false,newLowReference=false;
      if(IsBull(r[i]) && (highRef<0 || r[i].high>=r[highRef].high))
      {highRef=i;downCount=0;newHighReference=true;}
      else if(highRef>=0 && IsBear(r[i]) && r[i].high>r[highRef].high)
      {highRef=i;downCount=0;newHighReference=true;}

      if(IsBear(r[i]) && (lowRef<0 || r[i].low<=r[lowRef].low))
      {lowRef=i;upCount=0;newLowReference=true;}
      else if(lowRef>=0 && IsBull(r[i]) && r[i].low<r[lowRef].low)
      {lowRef=i;upCount=0;newLowReference=true;}

      if(highRef>=0 && !newHighReference)
      {
         if(r[i].low<r[i-1].low)
         {
            downCount++;
            if(downCount==3)
            {
               AddPivot(out,true,r[highRef].high,r[highRef].time,i,
                        r[i].time+PeriodSeconds(tf));
               highRef=-1;downCount=0;
            }
         }
         else if(!(IsBull(r[i]) && i==highRef)) downCount=0;
      }
      if(lowRef>=0 && !newLowReference)
      {
         if(r[i].high>r[i-1].high)
         {
            upCount++;
            if(upCount==3)
            {
               AddPivot(out,false,r[lowRef].low,r[lowRef].time,i,
                        r[i].time+PeriodSeconds(tf));
               lowRef=-1;upCount=0;
            }
         }
         else if(!(IsBear(r[i]) && i==lowRef)) upCount=0;
      }
   }
   // Chronological confirmation order
   for(int a=0;a<ArraySize(out)-1;a++)
      for(int b=a+1;b<ArraySize(out);b++)
         if(out[b].confirmIndex<out[a].confirmIndex)
         {SPivot t=out[a];out[a]=out[b];out[b]=t;}
}

void DeleteOurObjects()
{
   for(int i=ObjectsTotal(0,0,-1)-1;i>=0;i--)
   {
      string name=ObjectName(0,i,0,-1);
      if(StringFind(name,PREFIX)==0)ObjectDelete(0,name);
   }
}
void DrawLevel(string name,datetime t1,double price,datetime t2,color clr,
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
color TFColor(ENUM_TIMEFRAMES tf)
{
   if(tf==PERIOD_D1)return clrDodgerBlue;
   if(tf==PERIOD_H4)return clrOrange;
   return clrMediumSeaGreen;
}
void DrawPivots(ENUM_TIMEFRAMES tf,const MqlRates &r[],int n,const SPivot &p[])
{
   int highs=0,lows=0;
   for(int j=ArraySize(p)-1;j>=0;j--)
   {
      if(p[j].isHigh){if(highs>=InpMaxPivotsPerSide)continue;highs++;}
      else {if(lows>=InpMaxPivotsPerSide)continue;lows++;}
      datetime end=r[n-1].time+PeriodSeconds(tf);
      for(int k=p[j].confirmIndex+1;k<n;k++)
      {
         if((p[j].isHigh && r[k].close>p[j].price) ||
            (!p[j].isHigh && r[k].close<p[j].price))
         {end=r[k].time+PeriodSeconds(tf);break;}
      }
      string key=PREFIX+EnumToString(tf)+"_P_"+(p[j].isHigh?"H_":"L_")+(string)p[j].pivotTime;
      if(InpDrawPivotLevels)
         DrawLevel(key,p[j].pivotTime,p[j].price,end,TFColor(tf),
                   p[j].isHigh?STYLE_DASH:STYLE_DOT,1);
      if(InpDrawPivotMarks && ObjectCreate(0,key+"_A",OBJ_ARROW,0,p[j].pivotTime,p[j].price))
      {
         ObjectSetInteger(0,key+"_A",OBJPROP_ARROWCODE,p[j].isHigh?234:233);
         ObjectSetInteger(0,key+"_A",OBJPROP_COLOR,TFColor(tf));
         ObjectSetInteger(0,key+"_A",OBJPROP_HIDDEN,true);
         ObjectSetInteger(0,key+"_A",OBJPROP_SELECTABLE,false);
      }
   }
}

// Initialize from the latest alternating confirmed high/low pair.
// Subsequent updates follow the two-level protected structure cycle.
bool InitMarket(const SPivot &p[],SMarket &s,int &firstBar)
{
   int n=ArraySize(p);if(n<2)return false;
   int latest=n-1,other=-1;
   for(int j=n-2;j>=0;j--)if(p[j].isHigh!=p[latest].isHigh){other=j;break;}
   if(other<0)return false;
   s.havePH=true;s.havePL=true;s.threeCandleConfirmed=true;
   if(p[latest].isHigh)
   {
      s.trend=1;s.ph=p[latest].price;s.phTime=p[latest].pivotTime;
      s.pl=p[other].price;s.plTime=p[other].pivotTime;
   }
   else
   {
      s.trend=-1;s.pl=p[latest].price;s.plTime=p[latest].pivotTime;
      s.ph=p[other].price;s.phTime=p[other].pivotTime;
   }
   firstBar=p[latest].confirmIndex+1;
   return(firstBar>0);
}

void RunStructure(ENUM_TIMEFRAMES tf,const MqlRates &r[],int n,const SPivot &p[])
{
   SMarket s;int first=0;
   if(!InitMarket(p,s,first))
   {Print("[3CHA1030] ",EnumToString(tf),": insufficient alternating confirmed pivots to initialize protected levels.");return;}

   double correction=(s.trend==1?DBL_MAX:-DBL_MAX);
   datetime correctionTime=0;
   bool tracking=true;
   int next=0;
   while(next<ArraySize(p) && p[next].confirmIndex<=first)next++;

   for(int i=first;i<n;i++)
   {
      // Process newly confirmed pivots in chronological order.
      while(next<ArraySize(p) && p[next].confirmIndex<=i)
      {
         SPivot q=p[next];
         if(s.trend==1)
         {
            if(!q.isHigh){correction=q.price;correctionTime=q.pivotTime;tracking=true;}
            else if(!s.threeCandleConfirmed && q.pivotTime> s.phTime)
            {s.ph=q.price;s.phTime=q.pivotTime;s.havePH=true;s.threeCandleConfirmed=true;}
         }
         else
         {
            if(q.isHigh){correction=q.price;correctionTime=q.pivotTime;tracking=true;}
            else if(!s.threeCandleConfirmed && q.pivotTime>s.plTime)
            {s.pl=q.price;s.plTime=q.pivotTime;s.havePL=true;s.threeCandleConfirmed=true;}
         }
         next++;
      }

      if(s.trend==1)
      {
         if(tracking && r[i].low<correction){correction=r[i].low;correctionTime=r[i].time;}
         // Close above current protected high: correction low is immediately protected.
         if(r[i].close>s.ph)
         {
            if(tracking && correction<DBL_MAX){s.pl=correction;s.plTime=correctionTime;s.havePL=true;}
            s.threeCandleConfirmed=false;tracking=false;
         }
         if(r[i].low<s.pl)
         {
            if(s.threeCandleConfirmed && r[i].close<s.pl)
            {
               s.trend=-1;s.ph=r[i].high;s.phTime=r[i].time;s.havePH=true;
               s.threeCandleConfirmed=false;correction=r[i].high;correctionTime=r[i].time;tracking=true;
            }
            else {s.pl=r[i].low;s.plTime=r[i].time;}
         }
      }
      else
      {
         if(tracking && r[i].high>correction){correction=r[i].high;correctionTime=r[i].time;}
         if(r[i].close<s.pl)
         {
            if(tracking && correction>-DBL_MAX){s.ph=correction;s.phTime=correctionTime;s.havePH=true;}
            s.threeCandleConfirmed=false;tracking=false;
         }
         if(r[i].high>s.ph)
         {
            if(s.threeCandleConfirmed && r[i].close>s.ph)
            {
               s.trend=1;s.pl=r[i].low;s.plTime=r[i].time;s.havePL=true;
               s.threeCandleConfirmed=false;correction=r[i].low;correctionTime=r[i].time;tracking=true;
            }
            else {s.ph=r[i].high;s.phTime=r[i].time;}
         }
      }
   }

   datetime end=r[n-1].time+PeriodSeconds(tf);
   if(InpDrawProtectedLevels)
   {
      // Purple = protected high; gold = protected low (independent of trend color).
      if(s.havePH)DrawLevel(PREFIX+EnumToString(tf)+"_PROTECTED_HIGH",s.phTime,s.ph,end,clrMagenta,STYLE_SOLID,3);
      if(s.havePL)DrawLevel(PREFIX+EnumToString(tf)+"_PROTECTED_LOW",s.plTime,s.pl,end,clrGold,STYLE_SOLID,3);
   }
   Print("[3CHA1030] ",EnumToString(tf)," trend=",(s.trend>0?"BULL":"BEAR"),
         " PH=",DoubleToString(s.ph,_Digits)," PL=",DoubleToString(s.pl,_Digits),
         " threeCandleConfirmed=",(s.threeCandleConfirmed?"true":"false"));
}

void AnalyzeTF(ENUM_TIMEFRAMES tf,int requested)
{
   MqlRates r[];ArraySetAsSeries(r,false);ResetLastError();
   int n=CopyRates(_Symbol,tf,0,requested,r);
   if(n<20){Print("[3CHA1030] insufficient bars ",EnumToString(tf)," error=",GetLastError());return;}
   ArraySetAsSeries(r,false);
   if(r[n-1].time==iTime(_Symbol,tf,0))n--; // only closed candles
   if(n<20)return;
   SPivot p[];BuildPivots(tf,r,n,p);
   DrawPivots(tf,r,n,p);
   RunStructure(tf,r,n,p);
   Print("[3CHA1030] ",EnumToString(tf)," closedBars=",n," pivots=",ArraySize(p));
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
   if(InpDailyHistoryBars<300 || InpDailyHistoryBars>600 || InpMaxPivotsPerSide<1)
      return INIT_PARAMETERS_INCORRECT;
   PREFIX=PREFIX+(string)ChartID()+"_";
   DeleteOurObjects();RefreshAll();
   g_d1=iTime(_Symbol,PERIOD_D1,0);g_h4=iTime(_Symbol,PERIOD_H4,0);g_h1=iTime(_Symbol,PERIOD_H1,0);
   if(InpRefreshSeconds>0)EventSetTimer(InpRefreshSeconds);
   g_ready=true;return INIT_SUCCEEDED;
}
void OnTimer()
{
   if(!g_ready)return;
   datetime d=iTime(_Symbol,PERIOD_D1,0),h4=iTime(_Symbol,PERIOD_H4,0),h1=iTime(_Symbol,PERIOD_H1,0);
   if(d!=g_d1 || h4!=g_h4 || h1!=g_h1)
   {DeleteOurObjects();RefreshAll();g_d1=d;g_h4=h4;g_h1=h1;}
}
int OnCalculate(const int rates_total,const int prev_calculated,const datetime &time[],
 const double &open[],const double &high[],const double &low[],const double &close[],
 const long &tick_volume[],const long &volume[],const int &spread[]){return rates_total;}
void OnDeinit(const int reason){EventKillTimer();}
