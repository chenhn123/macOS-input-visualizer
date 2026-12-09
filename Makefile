input-visualizer: main.swift
	swiftc -O main.swift -o $@

clean:
	rm -f input-visualizer
