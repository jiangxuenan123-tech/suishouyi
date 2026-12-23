using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
namespace Suishouyi.Core;
public static class DoubaoClient {
 static readonly HttpClient client=new(){Timeout=TimeSpan.FromSeconds(30)};
 public static async Task<CodeBuddyResponse> RequestAsync(string prompt,string system,string model,string key,string baseUrl,CancellationToken token) {
  if(string.IsNullOrWhiteSpace(key))throw new AIException(AIError.LoginRequired,"请在设置中填写本人的豆包 API Key，并保存验证。");
  var endpoint=baseUrl.TrimEnd('/');if(!endpoint.EndsWith("/chat/completions"))endpoint+="/chat/completions";
  var payload=new Dictionary<string,object>{{"model",model},{"temperature",0.1},{"messages",new[]{new{role="system",content=system},new{role="user",content=prompt}}}};
  if(model.Contains("doubao-seed",StringComparison.OrdinalIgnoreCase))payload["thinking"]=new{type="disabled"};
  using var request=new HttpRequestMessage(HttpMethod.Post,endpoint);request.Headers.Authorization=new AuthenticationHeaderValue("Bearer",key);request.Content=new StringContent(JsonSerializer.Serialize(payload),Encoding.UTF8,"application/json");
  using var response=await client.SendAsync(request,token);
  if(!response.IsSuccessStatusCode)throw new AIException((int)response.StatusCode switch {401=>AIError.LoginRequired,408 or >=500=>AIError.Network,_=>AIError.ModelUnavailable},"豆包连接失败（HTTP "+(int)response.StatusCode+"）。请检查自己的 API Key、模型权限、网络和账户额度。");
  using var json=JsonDocument.Parse(await response.Content.ReadAsStringAsync(token));var root=json.RootElement;var text=root.GetProperty("choices")[0].GetProperty("message").GetProperty("content").GetString()?.Trim();
  if(string.IsNullOrEmpty(text))throw new InvalidDataException("豆包未返回有效内容，请重试。");
  return new(text,root.TryGetProperty("model",out var actual)?actual.GetString():model);
 }
}
