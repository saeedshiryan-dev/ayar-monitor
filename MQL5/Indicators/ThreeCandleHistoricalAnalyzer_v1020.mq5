//+------------------------------------------------------------------+
//| ThreeCandleHistoricalAnalyzer_v1020.mq5                           |
//| Historical market-structure visualizer, based on the 3-candle doc |
//| Analysis only; no trading operations.                              |
//+------------------------------------------------------------------+
#property strict
#property version "1.020"
#property description "Historical dual protected-level structure analyzer (D1/H4/H1)."

#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots 0

input int InpDailyHistoryBars=450; // 300..600
input int InpH4HistoryBars=2300;
input int InpH1HistoryBars=9000;
input bool InpAnalyzeD1=true;
input bool InpAnalyzeH4=true;
input bool InpAnalyzeH1=true;
input bool InpDrawPivotLevels=true;
input bool InpDrawProtectedLevels=true;
input bool InpDrawPivotMarks=false;
input int InpMaxPivotsPerSide=3;
input int InpRefreshSeconds=10;

string PREFIX="3CHA1020_";
bool g_ready=false;
datetime g_d1=0,g_h4=0,g_h1=0;

struct SCandidate
{
   bool high;
   double price;
   datetime pivot_time;
   int confirm_index;
   datetime confirm_time;
};

struct SState
{
   int direction;             // +1 bullish, -1 bearish
   double protected_high;
   double protected_low;
   bool continuation_confirmed; // completed 3-candle process since latest BOS
   bool have_high,have_low;
   datetime high_time,low_time;
};

bool Bull(const MqlRates &r){return r.close>r.open;}
bool Bear(const MqlRates &r){return r.close<r.open;}

bool Inside(const MqlRates &r[],int i)
{
   if(i<=0) return false;
   return r[i].high<=r[i-1].high && r[i].low>=r[i-1].low;
}

void ClearObjects()
{
   for(int i=ObjectsTotal(0,0,-1)-1;i>=0;i--)
   {
      string n=ObjectName(0,i,0,-1);
      if(StringFind(n,PREFIX)==0) ObjectDelete(0,n);
   }
}

void AddCandidate(SCandidate &a[],bool isHigh,double price,datetime ptime,int idx,datetime ctime)
{
   SCandidate x;
   x.high=isHigh;x.price=price;x.pivot_time=ptime;x.confirm_index=idx;x.confirm_time=ctime;
   int n=ArraySize(a);ArrayResize(a,n+1);a[n]=x;
}

// Three valid sequential wick breaks. Inside bars are ignored (do not advance).
// A qualifying chain is reset by a candle that does not make the required break.
void BuildCandidates(const ENUM_TIMEFRAMES tf,const MqlRates &r[],int n,SCandidate &out[])
{
   ArrayResize(out,0);
   int highRef=-1,lowRef=-1;
   int down=0,up=0,lastDown=-1,lastUp=-1;
   for(int i=0;i<n;i++)
   {
      if(highRef<0 && Bull(r[i])) highRef=i;
      else if(highRef>=0 && r[i].high>r[highRef].high && Bear(r[i]))
      { highRef=i;down=0;lastDown=-1; }
      else if(highRef>=0 && i>0)
      {
         if(Inside(r,i)) { /* excluded; chain is unchanged */ }
         else if(r[i].low<r[i-1].low)
         {
            if(lastDown>=0 && i==lastDown+1) down++; else down=1;
            lastDown=i;
            if(down==3)
            {
               AddCandidate(out,true,r[highRef].high,r[highRef].time,i,r[i].time+PeriodSeconds(tf));
               highRef=-1;down=0;lastDown=-1;
            }
         }
         else { down=0;lastDown=-1; }
      }

      if(lowRef<0 && Bear(r[i])) lowRef=i;
      else if(lowRef>=0 && r[i].low<r[lowRef].low && Bull(r[i]))
      { lowRef=i;up=0;lastUp=-1; }
      else if(lowRef>=0 && i>0)
      {
         if(Inside(r,i)) { /* excluded; chain is unchanged */ }
         else if(r[i].high>r[i-1].high)
         {
            if(lastUp>=0 && i==lastUp+1) up++; else up=1;
            lastUp=i;
            if(up==3)
            {
               AddCandidate(out,false,r[lowRef].low,r[lowRef].time,i,r[i].time+PeriodSeconds(tf));
               lowRef=-1;up=0;lastUp=-1;
            }
         }
         else { up=0;lastUp=-1; }
      }
   }
   // Sort by confirmation index (chronological causal order)
   int m=ArraySize(out);
   for(int a=0;a<m-1;a++) for(int b=a+1;b<m;b++)
      if(out[b].confirm_index<out[a].confirm_index)
      { SCandidate t=out[a];out[a]=out[b];out[b]=t; }
}

int FindIndex(const MqlRates &r[],int n,datetime t)
{
   for(int i=0;i<n;i++) if(r[i].time>=t) return i;
   return -1;
}

void DrawLine(string name,datetime t1,double p1,datetime t2,double p2,color c,ENUM_LINE_STYLE style,int width)
{
   if(t2<=t1) return;
   if(ObjectCreate(0,name,OBJ_TREND,0,t1,p1,t2,p2))
   {
      ObjectSetInteger(0,name,OBJPROP_RAY_RIGHT,false);
      ObjectSetInteger(0,name,OBJPROP_COLOR,c);
      ObjectSetInteger(0,name,OBJPROP_STYLE,style);
      ObjectSetInteger(0,name,OBJPROP_WIDTH,width);
      ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
   }
}

void DrawCandidates(const ENUM_TIMEFRAMES tf,const MqlRates &r[],int n,const SCandidate &c[])
{
   int hc=InpMaxPivotsPerSide,lc=InpMaxPivotsPerSide;
   for(int j=ArraySize(c)-1;j>=0;j--)
   {
      if(c[j].high){if(hc<=0)continue;hc--;} else {if(lc<=0)continue;lc--;}
      string key=PREFIX+EnumToString(tf)+"_P_"+(c[j].high?"H_":"L_")+(string)c[j].pivot_time;
      datetime end=r[n-1].time+PeriodSeconds(tf);
      for(int k=c[j].confirm_index+1;k<n;k++)
      {
         if((c[j].high && r[k].close>c[j].price)||(!c[j].high && r[k].close<c[j].price))
         {end=r[k].time+PeriodSeconds(tf);break;}
      }
      if(InpDrawPivotLevels) DrawLine(key+"_L",c[j].pivot_time,c[j].price,end,c[j].price,
         tf==PERIOD_D1?clrDodgerBlue:(tf==PERIOD_H4?clrOrange:clrMediumSeaGreen),
         c[j].high?STYLE_DASH:STYLE_DOT,1);
      if(InpDrawPivotMarks)
      {
         if(ObjectCreate(0,key+"_M",OBJ_ARROW,0,c[j].pivot_time,c[j].price))
         {
            ObjectSetInteger(0,key+"_M",OBJPROP_ARROWCODE,c[j].high?234:233);
            ObjectSetInteger(0,key+"_M",OBJPROP_COLOR,tf==PERIOD_D1?clrDodgerBlue:(tf==PERIOD_H4?clrOrange:clrMediumSeaGreen));
            ObjectSetInteger(0,key+"_M",OBJPROP_HIDDEN,true);
            ObjectSetInteger(0,key+"_M",OBJPROP_SELECTABLE,false);
         }
      }
      if(hc<=0 && lc<=0) break;
   }
}

// Initialize regime deterministically from the most recent confirmed pivot pair.
// If latest confirmed candidate is a high, use the prior low as the bullish anchor;
// if latest is a low, use the prior high as the bearish anchor.
bool InitializeState(const SCandidate &c[],int nC,SState &s,int &startIndex)
{
   s.direction=0;s.have_high=false;s.have_low=false;s.continuation_confirmed=true;
   s.protected_high=0;s.protected_low=0;s.high_time=0;s.low_time=0;startIndex=-1;
   if(nC<2) return false;
   SCandidate latest=c[nC-1],prior;
   int pi=-1;
   for(int i=nC-2;i>=0;i--)
      if(c[i].high!=latest.high){pi=i;break;}
   if(pi<0) return false;
   prior=c[pi];
   if(latest.high)
   {
      s.direction=1;s.protected_high=latest.price;s.high_time=latest.pivot_time;s.have_high=true;
      s.protected_low=prior.price;s.low_time=prior.pivot_time;s.have_low=true;
   }
   else
   {
      s.direction=-1;s.protected_low=latest.price;s.low_time=latest.pivot_time;s.have_low=true;
      s.protected_high=prior.price;s.high_time=prior.pivot_time;s.have_high=true;
   }
   startIndex=latest.confirm_index+1;
   return true;
}

void AnalyzeStructure(const ENUM_TIMEFRAMES tf,const MqlRates &r[],int n,const SCandidate &c[])
{
   SState s;int start=-1;
   if(!InitializeState(c,ArraySize(c),s,start))
   {
      Print("[3CHA1020] ",EnumToString(tf)," no valid initial alternating pivot pair; structure omitted.");
      return;
   }
   // Track the current correction extreme; a confirmed pivot is used as the correction anchor.
   double correctionExtreme=(s.direction>0?DBL_MAX:-DBL_MAX);
   datetime correctionTime=0;
   bool tracking=true;
   int cursor=0;
   while(cursor<ArraySize(c) && c[cursor].confirm_index<=start) cursor++;

   datetime phStart=s.high_time,plStart=s.low_time;
   datetime lastChange=r[start-1].time+PeriodSeconds(tf);
   for(int i=MathMax(0,start);i<n;i++)
   {
      while(cursor<ArraySize(c) && c[cursor].confirm_index<=i)
      {
         SCandidate p=c[cursor];
         if(s.direction>0 && !p.high)
         { correctionExtreme=p.price;correctionTime=p.pivot_time;tracking=true; }
         else if(s.direction<0 && p.high)
         { correctionExtreme=p.price;correctionTime=p.pivot_time;tracking=true; }
         cursor++;
      }

      if(s.direction>0)
      {
         if(tracking && r[i].low<correctionExtreme){correctionExtreme=r[i].low;correctionTime=r[i].time;}
         // BOS above protected high: correction low is immediately protected low;
         // new protected high awaits three-candle high candidate.
         if(r[i].close>s.protected_high)
         {
            if(tracking && correctionExtreme<DBL_MAX)
            { s.protected_low=correctionExtreme;s.low_time=correctionTime;s.have_low=true; }
            s.continuation_confirmed=false;
            lastChange=r[i].time+PeriodSeconds(tf);
            tracking=false;
         }
         // The current completed 3-candle high process confirms the new protected high.
         while(cursor<ArraySize(c) && c[cursor].confirm_index<=i)
         {
            SCandidate p=c[cursor];
            if(p.high && !s.continuation_confirmed)
            { s.protected_high=p.price;s.high_time=p.pivot_time;s.continuation_confirmed=true;lastChange=p.confirm_time; }
            cursor++;
         }
         if(r[i].low<s.protected_low)
         {
            if(s.continuation_confirmed && r[i].close<s.protected_low)
            {
               // MSS to bearish: reverse levels; provisional phase begins.
               s.direction=-1;s.protected_high=r[i].high;s.high_time=r[i].time;
               s.continuation_confirmed=false;correctionExtreme=r[i].low;correctionTime=r[i].time;tracking=true;
               lastChange=r[i].time+PeriodSeconds(tf);
            }
            else {s.protected_low=r[i].low;s.low_time=r[i].time;lastChange=r[i].time+PeriodSeconds(tf);}
         }
      }
      else
      {
         if(tracking && r[i].high>correctionExtreme){correctionExtreme=r[i].high;correctionTime=r[i].time;}
         if(r[i].close<s.protected_low)
         {
            if(tracking && correctionExtreme>-DBL_MAX)
            { s.protected_high=correctionExtreme;s.high_time=correctionTime;s.have_high=true; }
            s.continuation_confirmed=false;lastChange=r[i].time+PeriodSeconds(tf);tracking=false;
         }
         while(cursor<ArraySize(c) && c[cursor].confirm_index<=i)
         {
            SCandidate p=c[cursor];
            if(!p.high && !s.continuation_confirmed)
            { s.protected_low=p.price;s.low_time=p.pivot_time;s.continuation_confirmed=true;lastChange=p.confirm_time; }
            cursor++;
         }
         if(r[i].high>s.protected_high)
         {
            if(s.continuation_confirmed && r[i].close>s.protected_high)
            {
               s.direction=1;s.protected_low=r[i].low;s.low_time=r[i].time;
               s.continuation_confirmed=false;correctionExtreme=r[i].high;correctionTime=r[i].time;tracking=true;
               lastChange=r[i].time+PeriodSeconds(tf);
            }
            else {s.protected_high=r[i].high;s.high_time=r[i].time;lastChange=r[i].time+PeriodSeconds(tf);}
         }
      }
   }
   datetime end=r[n-1].time+PeriodSeconds(tf);
   if(InpDrawProtectedLevels)
   {
      color hiClr=(s.direction>0?clrLimeGreen:clrTomato);
      color loClr=(s.direction>0?clrLimeGreen:clrTomato);
      if(s.have_high) DrawLine(PREFIX+EnumToString(tf)+"_PH",s.high_time,s.protected_high,end,s.protected_high,hiClr,STYLE_SOLID,2);
      if(s.have_low) DrawLine(PREFIX+EnumToString(tf)+"_PL",s.low_time,s.protected_low,end,s.protected_low,loClr,STYLE_SOLID,2);
   }
   Print("[3CHA1020] ",EnumToString(tf)," regime=",s.direction>0?"BULL":"BEAR",
         " protectedHigh=",DoubleToString(s.protected_high,_Digits),
         " protectedLow=",DoubleToString(s.protected_low,_Digits),
         " 3cConfirmed=",s.continuation_confirmed);
}

void AnalyzeTF(ENUM_TIMEFRAMES tf,int requested)
{
   if(requested<10)return;
   MqlRates r[];ArraySetAsSeries(r,false);ResetLastError();
   int copied=CopyRates(_Symbol,tf,0,requested,r);
   if(copied<10){Print("[3CHA1020] CopyRates insufficient ",EnumToString(tf)," err=",GetLastError());return;}
   ArraySetAsSeries(r,false);
   datetime forming=iTime(_Symbol,tf,0);
   if(r[copied-1].time==forming)copied--;
   if(copied<10)return;
   SCandidate c[];BuildCandidates(tf,r,copied,c);
   DrawCandidates(tf,r,copied,c);
   AnalyzeStructure(tf,r,copied,c);
   Print("[3CHA1020] ",EnumToString(tf)," bars=",copied," 3-candle pivots=",ArraySize(c));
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
   ClearObjects();RefreshAll();
   g_d1=iTime(_Symbol,PERIOD_D1,0);g_h4=iTime(_Symbol,PERIOD_H4,0);g_h1=iTime(_Symbol,PERIOD_H1,0);
   if(InpRefreshSeconds>0)EventSetTimer(InpRefreshSeconds);
   g_ready=true;return INIT_SUCCEEDED;
}

void OnTimer()
{
   if(!g_ready)return;
   datetime d=iTime(_Symbol,PERIOD_D1,0),h4=iTime(_Symbol,PERIOD_H4,0),h1=iTime(_Symbol,PERIOD_H1,0);
   if(d!=g_d1 || h4!=g_h4 || h1!=g_h1)
   {ClearObjects();RefreshAll();g_d1=d;g_h4=h4;g_h1=h1;}
}

int OnCalculate(const int rates_total,const int prev_calculated,const datetime &time[],
 const double &open[],const double &high[],const double &low[],const double &close[],
 const long &tick_volume[],const long &volume[],const int &spread[])
{return rates_total;}

void OnDeinit(const int reason){EventKillTimer();}
