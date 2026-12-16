#!/bin/zsh
# Source this to load the API keys the tools and live tests read, without printing them:
#   source tools/dev-keys.sh
#
#   OPENROUTER_API_KEY  OpenRouter models (default GPT-6.3 Astra, high reasoning)
#   SONIOX_API_KEY      optional speech recognition, omitted for Apple Speech
#   CEREBRAS_API_KEY    } direct models selected explicitly in Setup
#   GMI_API_KEY         }
#
# Keys already in the environment are kept. To load them from somewhere of your own (a
# password manager, the Keychain), write the exports in tools/dev-keys.local.sh, which is not
# tracked. Never put a key in a tracked file.

if [[ -f "${0:A:h}/dev-keys.local.sh" ]]; then
  source "${0:A:h}/dev-keys.local.sh"
fi
