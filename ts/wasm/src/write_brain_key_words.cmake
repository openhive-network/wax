# Writes the JS module of the brain key word list: its default export is the content of hive's words.b64 (the base64
# of the deflate compressed list, a quoted string). Run with -DINPUT=<words.b64> -DOUTPUT=<brain_key_words.ts>.
file( READ "${INPUT}" word_list_b64 )
file( WRITE "${OUTPUT}" "export default ${word_list_b64};\n" )
