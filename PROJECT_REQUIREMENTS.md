# OS Lab Project — Requirements

| Field | Value |
|---|---|
| **Project Title** | Configuration Management Tool |
| **Description** | Build a shell-based configuration management tool that reads a YAML-like config file, applies system settings (creates users, sets environment variables, installs packages, modifies files) via functions, and reports configuration drift. |
| **Difficulty** | High |
| **Key Technologies** | Shell Functions, Config Management, Conditionals, Automation |
| **Language** | Bash |
| **Total Marks** | 25 |
| **Domain / Application Area** | Infrastructure as Code |

## Required features (from the description)

1. **Read a YAML-like config file**: parse it in Bash.
2. **Apply system settings through functions**:
   - Create users
   - Set environment variables
   - Install packages
   - Modify files
3. **Report configuration drift**: compare what the config asks for with the system's actual state, and report the differences.

## Technologies the tool must show

- **Shell Functions**: each task lives in its own function.
- **Config Management**: the desired state is declared in a config file.
- **Conditionals**: check the current state before changing anything.
- **Automation**: one command applies the whole configuration.
