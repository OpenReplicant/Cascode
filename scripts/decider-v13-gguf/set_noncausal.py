"""Copy a GGUF adding <arch>.attention.causal = false (llama.cpp reads it for every architecture)."""
import sys
sys.path.insert(0, sys.argv[3] + "/gguf-py")
sys.path.insert(0, sys.argv[3] + "/gguf-py/gguf/scripts")
import gguf
from gguf_new_metadata import MetadataDetails, copy_with_new_metadata
reader = gguf.GGUFReader(sys.argv[1], "r")
arch = reader.get_field(gguf.Keys.General.ARCHITECTURE).contents()
writer = gguf.GGUFWriter(sys.argv[2], arch=arch, endianess=reader.endianess)
copy_with_new_metadata(reader, writer, {gguf.Keys.Attention.CAUSAL.format(arch=arch): MetadataDetails(gguf.GGUFValueType.BOOL, False)}, [])
