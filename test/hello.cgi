#!/bin/sh
# Test CGI program for WebApp::CGI.
echo "Status: 201"
echo "Content-Type: text/plain"
echo ""
echo "script_name=$SCRIPT_NAME"
echo "path_info=$PATH_INFO"
echo "query=$QUERY_STRING"
echo "method=$REQUEST_METHOD"
echo "input=$(cat)"
