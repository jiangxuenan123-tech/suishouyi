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
 public static void AddControls(TableLayoutPanel parent,AppSettings settings,Action save) {
  var title=new Label{Text="豆包 API（使用本人账户与额度）",AutoSize=true,Dock=DockStyle.Top};parent.Controls.Add(title);
  var engine=new ComboBox{Dock=DockStyle.Top,DropDownStyle=ComboBoxStyle.DropDownList};engine.Items.AddRange(new object[]{"豆包 API","CodeBuddy"});engine.SelectedIndex=settings.AIProvider=="codebuddy"?1:0;parent.Controls.Add(engine);
  var key=new TextBox{Dock=DockStyle.Top,UseSystemPasswordChar=true,PlaceholderText="粘贴自己的火山方舟 API Key"};key.Text=Key(settings);parent.Controls.Add(key);
  var model=new TextBox{Dock=DockStyle.Top,Text=settings.DoubaoModelId,PlaceholderText="豆包模型 ID / 推理接入点 ID"};parent.Controls.Add(model);
  var status=new Label{AutoSize=true,Dock=DockStyle.Top,Text="Key 加密保存在当前 Windows 用户下，不随安装包分发。"};
  var verify=new Button{Text="保存并验证豆包",AutoSize=true};verify.Click+=async(_,_)=>{verify.Enabled=false;try{await DoubaoClient.RequestAsync("View Diff","译为简体中文，只输出译文。",model.Text.Trim(),key.Text.Trim(),settings.DoubaoBaseURL,CancellationToken.None);SaveKey(settings,key.Text);settings.DoubaoModelId=model.Text.Trim();settings.AIProvider="doubao";settings.SetupCompleted=true;save();status.Text="连接成功，已启用豆包。";}catch(Exception ex){status.Text=ex.Message;}finally{verify.Enabled=true;}};parent.Controls.Add(verify);
  engine.SelectedIndexChanged+=(_,_)=>{settings.AIProvider=engine.SelectedIndex==1?"codebuddy":"doubao";save();};
  var guide=new LinkLabel{Text="打开随包接入教程",AutoSize=true};guide.LinkClicked+=(_,_)=>System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Path.Combine(AppContext.BaseDirectory,"豆包接入教程.html")){UseShellExecute=true});parent.Controls.Add(guide);parent.Controls.Add(status);
 }
}
