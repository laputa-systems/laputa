#!/bin/xsh
##! Give the desktop user its home directory: images are built with every file owned by root.
let account = user.lookup("laputa")?
account.home.mkdir()
fs.set_owner(account.home, uid: account.uid, gid: account.gid)
account.home.chmod(0o700)
