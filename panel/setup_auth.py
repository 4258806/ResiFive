#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""setup_auth.py - 生成 ResiFive 面板账号(只存哈希)。
用法: python3 setup_auth.py [用户名]
密码随机生成,只打印一次;面板只存 PBKDF2 哈希,明文不在任何文件里。
已存在账号时不覆盖(要改密码先删账号文件再跑)。"""
import os
import secrets
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import panel  # noqa: E402


def main():
    username = sys.argv[1] if len(sys.argv) > 1 else "admin"
    if panel.load_auth() is not None:
        print("面板账号已存在,不覆盖(要改密码先删账号文件再跑)")
        print(f"账号文件: {panel.auth_path()}")
        return 0
    password = secrets.token_urlsafe(16)
    panel.save_auth(username, password)
    print("面板账号已生成(只存哈希):")
    print(f"  用户名: {username}")
    print(f"  密码: {password}")
    print("  密码只打印这一次,请记好;忘记了要删账号文件重建。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
