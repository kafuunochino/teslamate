# 特友会文档站

此目录使用 Docusaurus 3，保留上游英文资料和旧链接。应用本身的部署与更新见[项目说明](../README.md)和[升级指南](../UPGRADE.zh-CN.md)。

在完整仓库内使用 Node.js 22.12 或更高的 22.x 版本。首页引用仓库中的 [4.2 演示截图](../docs/teyouhui/README.md)。

```bash
cd website
npm ci
npm start -- --port 3300 --no-open
```

本地访问 `http://localhost:3300`。运行 `npm run build` 后，静态站点生成在 `website/build`。发布到独立域名根路径时，先把 `DOCS_URL` 设置为该域名的完整 HTTPS 地址，用于生成规范链接和站点地图。
