# SsScripts

RelayDock 的公开安装脚本和程序包。服务器执行下面的命令即可安装，不需要 Go。

## 安装

首次安装管理命令并打开菜单：

```bash
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/rdui.sh | sudo bash
```

按提示选择：

1. 安装面板 `rd-server`
2. 安装节点 `rd-agent`

装好面板后，登录后台新建节点，复制弹窗里的一键命令到节点机器执行。同机节点把面板地址换成 `local`。

安装完成后会打印管理端地址、端口和登录信息。之后日常管理：

```bash
sudo rdui
```

## 管理

```bash
sudo rdui              # 打开菜单
sudo rdui status       # 查看状态
sudo rdui update       # 更新程序
sudo rdui restart      # 重启
sudo rdui log -f       # 看日志
sudo rdui cert         # 证书
```

## 卸载

```bash
sudo rdui uninstall              # 部分卸载，保留配置和数据
sudo rdui uninstall all full     # 完全卸载
```

完全卸载只删除本程序的安装目录、配置和数据，不会删除 xray、sing-box 或其他软件。
