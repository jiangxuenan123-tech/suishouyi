using System.Runtime.InteropServices;
using System.Text;
using Suishouyi.Core;
namespace Suishouyi.App;
internal static class DoubaoSettings {
 [StructLayout(LayoutKind.Sequential)]struct Blob {public int Size;public IntPtr Data;}
 [DllImport("crypt32.dll",SetLastError=true,CharSet=CharSet.Unicode)]static extern bool CryptProtectData(ref Blob input,string? description,IntPtr entropy,IntPtr reserved,IntPtr prompt,uint flags,out Blob output);
 [DllImport("crypt32.dll",SetLastError=true)]static extern bool CryptUnprotectData(ref Blob input,IntPtr description,IntPtr entropy,IntPtr reserved,IntPtr prompt,uint flags,out Blob output);
 [DllImport("kernel32.dll")]static extern IntPtr LocalFree(IntPtr memory);
 static byte[] Transform(byte[] bytes,bool protect){var input=new Blob{Size=bytes.Length,Data=Marshal.AllocHGlobal(bytes.Length)};try{Marshal.Copy(bytes,0,input.Data,bytes.Length);Blob output;bool ok=protect?CryptProtectData(ref input,null,IntPtr.Zero,IntPtr.Zero,IntPtr.Zero,1,out output):CryptUnprotectData(ref input,IntPtr.Zero,IntPtr.Zero,IntPtr.Zero,IntPtr.Zero,1,out output);if(!ok)throw new System.ComponentModel.Win32Exception();try{var result=new byte[output.Size];Marshal.Copy(output.Data,result,0,result.Length);return result;}finally{LocalFree(output.Data);}}finally{Marshal.FreeHGlobal(input.Data);}}
 public static string Key(AppSettings settings){if(string.IsNullOrEmpty(settings.ProtectedDoubaoKey))return "";return Encoding.UTF8.GetString(Transform(Convert.FromBase64String(settings.ProtectedDoubaoKey),false));}
 public static void SaveKey(AppSettings settings,string key)=>settings.ProtectedDoubaoKey=Convert.ToBase64String(Transform(Encoding.UTF8.GetBytes(key.Trim()),true));
}

internal sealed class DoubaoSetupWindow : Form {
 readonly AppSettings settings;
 readonly Action save;
 readonly TextBox key = new() { UseSystemPasswordChar=true, Dock=DockStyle.Top };
 readonly TextBox model = new() { Dock=DockStyle.Top };
 readonly Label progress = new() { AutoSize=true, Dock=DockStyle.Top };
 readonly Label heading = new() { AutoSize=true, Dock=DockStyle.Top };
 readonly TableLayoutPanel body = new() { Dock=DockStyle.Fill, ColumnCount=1, AutoScroll=true, Padding=new(0,18,0,0) };
 int step=1;
 bool checking, verified, exiting;
 public bool IsVerifying=>checking;
 string message="";
 public DoubaoSetupWindow(AppSettings settings, Action save) {
  this.settings=settings; this.save=save;
  Text="随手译 · 豆包接入"; ClientSize=new(580,470); MinimumSize=new(500,440);
  StartPosition=FormStartPosition.CenterScreen; Font=new("Microsoft YaHei UI",11); AutoScaleMode=AutoScaleMode.Dpi; AutoScaleDimensions=new(96,96);
  MaximizeBox=false; Padding=new(26);
  var layout=new TableLayoutPanel{Dock=DockStyle.Fill, ColumnCount=1, RowCount=3};
  layout.ColumnStyles.Add(new(SizeType.Percent,100)); layout.RowStyles.Add(new(SizeType.AutoSize)); layout.RowStyles.Add(new(SizeType.AutoSize)); layout.RowStyles.Add(new(SizeType.Percent,100));
  body.ColumnStyles.Add(new(SizeType.Percent,100));
  progress.Margin=new(0,0,0,16); heading.Font=new(Font.FontFamily,22,FontStyle.Bold);
  layout.Controls.Add(progress); layout.Controls.Add(heading); layout.Controls.Add(body); Controls.Add(layout);
  key.Text=DoubaoSettings.Key(settings); key.PlaceholderText="从火山方舟复制的 API Key";
  model.Text=settings.DoubaoModelId; model.PlaceholderText="模型 ID 或 ep- 接入点 ID";
  FormClosing+=(_,e)=>{if(exiting)return;e.Cancel=true;if(!checking)Hide();};
  Render();
 }
 public void ShowWizard(bool edit=false) {
  if(!checking&&(edit||(verified&&!Visible))){step=2;verified=false;message="";Render();}
  Show(); Activate();
 }
 public void CloseForExit(){exiting=true;Close();}
 Label Copy(string text)=>new(){Text=text,AutoSize=true,Dock=DockStyle.Top,Margin=new(0,0,0,12),MaximumSize=new(500,0)};
 Button Button(string text,Action click){var button=new Button{Text=text,AutoSize=true,Padding=new(12,6,12,6),Enabled=!checking,Margin=new(0,0,8,0)};button.Click+=(_,_)=>click();return button;}
 void Actions(params Button[] buttons){var row=new FlowLayoutPanel{AutoSize=true,Dock=DockStyle.Top,Margin=new(0,8,0,0)};row.Controls.AddRange(buttons);body.Controls.Add(row);}
 void Open(string location)=>System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(location){UseShellExecute=true});
 void MoveTo(int next){step=next;message="";Render();}
 void Render(){
  body.SuspendLayout();
  foreach(Control control in body.Controls.Cast<Control>().ToArray()){body.Controls.Remove(control);if(control!=key&&control!=model)control.Dispose();}
  progress.Text=$"第 {step} 步 / 3     准备账号  →  填写凭据  →  验证并使用";
  if(step==1){
   heading.Text="准备自己的火山方舟账号";
   body.Controls.Add(Copy("随手译通过豆包提供翻译。使用本人火山方舟账号，调用费用由自己的账户承担。"));
   body.Controls.Add(Copy("① 登录火山方舟，按官方要求完成实名和服务开通。\n② 开通要使用的豆包文本模型，复制模型 ID 或推理接入点 ID。\n③ 在 API Key 管理中创建并复制自己的 API Key。"));
   Actions(Button("打开火山方舟",()=>Open("https://console.volcengine.com/ark/")),Button("查看随包教程",()=>Open(Path.Combine(AppContext.BaseDirectory,"豆包接入教程.html"))));
   Actions(Button("下一步",()=>MoveTo(2)),Button("稍后设置",Hide));
  }else if(step==2){
   heading.Text="填写两个信息";
   body.Controls.Add(Copy("API Key · 从火山方舟的 API Key 管理中复制，用于验证你的账号。"));
   body.Controls.Add(key);
   var show=new CheckBox{Text="显示 Key",AutoSize=true,Checked=!key.UseSystemPasswordChar};show.CheckedChanged+=(_,_)=>key.UseSystemPasswordChar=!show.Checked;
   var row=new FlowLayoutPanel{AutoSize=true,Dock=DockStyle.Top};row.Controls.Add(Button("粘贴",()=>{if(Clipboard.ContainsText())key.Text=Clipboard.GetText().Trim();}));row.Controls.Add(show);body.Controls.Add(row);
   body.Controls.Add(Copy("模型 ID · 从已开通模型或推理接入点复制；预填值需要与你的账号权限一致。"));
   body.Controls.Add(model);
   Actions(Button("上一步",()=>MoveTo(1)),Button("下一步",()=>{if(string.IsNullOrWhiteSpace(key.Text)||string.IsNullOrWhiteSpace(model.Text)){MessageBox.Show("请填写 API Key 和模型 ID。");return;}MoveTo(3);}),Button("稍后设置",Hide));
  }else if(verified){
   heading.Text="可以开始使用了";
   body.Controls.Add(Copy("连接成功，豆包配置已保存。"));
   body.Controls.Add(Copy("选中文字后，按 Ctrl+Shift+F8 翻译，Ctrl+Shift+F9 解释。没有选中文字时可框选截图。"));
   body.Controls.Add(Copy("以上为默认快捷键，可在托盘设置中修改。"));
   Actions(Button("完成",Hide));
  }else{
   heading.Text="验证豆包连接";
   body.Controls.Add(Copy("确认模型 ID："+model.Text.Trim()));
   body.Controls.Add(Copy("验证会向豆包发送一次简短的翻译请求，使用你的账户额度。成功后保存并切换到豆包。"));
   body.Controls.Add(Copy(message));
   Actions(Button("返回修改",()=>MoveTo(2)),Button(checking?"正在验证…":"验证并保存",async()=>await Verify()),Button("稍后设置",Hide));
  }
  Theme.Get(settings.ThemeId).Apply(this);body.ResumeLayout();
 }
 async Task Verify(){
  if(checking)return;
  var candidateKey=key.Text.Trim();var candidateModel=model.Text.Trim();
  checking=true;message="正在连接火山方舟，请稍候…";Render();
  try{
   await DoubaoClient.RequestAsync("View Diff","译为简体中文，只输出译文。",candidateModel,candidateKey,settings.DoubaoBaseURL,CancellationToken.None);
   if(exiting)return;
   var originalKey=settings.ProtectedDoubaoKey;var originalModel=settings.DoubaoModelId;var originalProvider=settings.AIProvider;var originalSetup=settings.SetupCompleted;
   try {DoubaoSettings.SaveKey(settings,candidateKey);settings.DoubaoModelId=candidateModel;settings.AIProvider="doubao";settings.SetupCompleted=true;save();verified=true;}
   catch {settings.ProtectedDoubaoKey=originalKey;settings.DoubaoModelId=originalModel;settings.AIProvider=originalProvider;settings.SetupCompleted=originalSetup;throw;}
  }catch(Exception ex){
   message=ex switch{
    AIException ai when ai.Kind==AIError.LoginRequired=>"API Key 验证失败。请在火山方舟重新复制有效 Key，返回修改。",
    AIException ai when ai.Kind==AIError.ModelUnavailable=>"模型或额度不可用。请确认模型已开通、ID 正确且额度充足，再返回修改或重试。",
    AIException ai when ai.Kind==AIError.Network=>"连接失败或超时。请确认本机可以访问火山方舟后重试。",
    HttpRequestException or TaskCanceledException=>"连接失败或超时。请确认本机可以访问火山方舟后重试。",
    _=>"验证或保存失败。请检查网络和本机设置后重试。"
   };message+="\n原有配置已保留。";
  }finally{checking=false;if(!exiting)Render();}
 }
}
