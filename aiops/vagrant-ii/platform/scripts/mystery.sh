#!/usr/bin/env bash
sed -i 's|proxy_pass http://web_pool;|proxy_pass http://web_poll;|' ansible/templates/lb-site.conf.j2
echo "A change has been applied to the repository."
