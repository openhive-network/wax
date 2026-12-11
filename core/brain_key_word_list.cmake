# Generates `brain_key_word_list.hpp` with the size and the SHA-256 of hive's brain key word list (words.txt, one
# word per line). The wasm does not carry the list, it gets it from a separate JS file, and checks it against these
# values before generating a brain key from it.
function( wax_generate_brain_key_word_list_header hive_root_path output_dir )
  set( words_file "${hive_root_path}/libraries/protocol/words.txt" )
  set_property( DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${words_file}" )

  file( SHA256 "${words_file}" WAX_BRAIN_KEY_WORD_LIST_SHA256 )
  file( STRINGS "${words_file}" words )
  list( LENGTH words WAX_BRAIN_KEY_WORD_LIST_SIZE )

  configure_file( "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/brain_key_word_list.hpp.in" "${output_dir}/brain_key_word_list.hpp" @ONLY )
endfunction()
