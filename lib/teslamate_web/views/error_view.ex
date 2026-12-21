defmodule TeslaMateWeb.ErrorView do
  use TeslaMateWeb, :view

  # Errors can occur before the session, database or application layout is available.
  def template_not_found(<<code::binary-size(3), ".html">>, %{conn: conn}) do
    {heading, hint} = description(code)
    render("status.html", conn: conn, code: code, heading: heading, hint: hint)
  end

  def template_not_found(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end

  defp description("404"), do: {"找不到这个页面", "链接可能已失效，或当前账号没有访问权限。"}
  defp description("429"), do: {"访问太频繁", "请稍等片刻，再打开这个页面。"}
  defp description("403"), do: {"请求未通过验证", "请重新打开原页面，确认登录状态后再继续。"}
  defp description("413"), do: {"提交的内容过大", "请减小文件大小后重试。"}
  defp description("4" <> _), do: {"无法处理这次请求", "请检查链接和填写的内容后再试。"}
  defp description(_), do: {"暂时无法加载", "服务遇到了一些问题，请稍后再试。如果刚刚提交过更改，请先确认保存结果。"}
end
