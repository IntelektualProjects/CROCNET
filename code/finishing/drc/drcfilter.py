#!/usr/bin/env python3
import re
import sys

def parse_file(filename):
    pattern = re.compile(r'TOTAL Result Count\s*=\s*(\d+)')
    with open(filename, 'r') as file:
        for line in file:
            match = pattern.search(line)
            if match and int(match.group(1)) != 0:
                print(line.strip())

if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <input_file>")
        sys.exit(1)

    parse_file(sys.argv[1])
