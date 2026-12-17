cd client
gleam format
cd ../server
gleam format
cd ../shared
gleam format
cd ..
python3 scripts/check_comments.py
