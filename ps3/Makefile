# Ondelo PS3 Receiver — PSL1GHT Native Homebrew Makefile
# Builds Ondelo-ps3.pkg via: make pkg

.SUFFIXES:
ifeq ($(strip $(PSL1GHT)),)
$(error "Please set PSL1GHT in your environment")
endif

include $(PSL1GHT)/ppu_rules

TARGET      := Ondelo-ps3
BUILD       := build
TITLE       := Ondelo
APPID       := ONDL00001
CONTENTID   := UP0001-$(APPID)_00-ONDELOPS3REC0001

CFLAGS      := -O2 -Wall -mcpu=cell $(MACHDEP) -Isource -I$(PSL1GHT)/ppu/include -I$(PS3DEV)/portlibs/ppu/include
LDFLAGS     := $(MACHDEP) -L$(PSL1GHT)/ppu/lib -L$(PS3DEV)/portlibs/ppu/lib
LIBS        := -lnetctl -lnet -lsysutil -laudio -lrsx -lgcm_sys -lio -lsysmodule -lrt -llv2 -lm

OBJS        := $(BUILD)/main.o

.PHONY: all clean pkg

all: $(TARGET).elf

$(BUILD):
	@mkdir -p $(BUILD)

$(BUILD)/%.o: source/%.c | $(BUILD)
	@echo "compiling $< ..."
	@$(CC) $(CFLAGS) -c $< -o $@

$(TARGET).elf: $(OBJS)
	@echo "linking $@ ..."
	@$(CC) $(LDFLAGS) $(OBJS) $(LIBS) -o $@

pkg: $(TARGET).elf
	@mkdir -p $(BUILD)/pkg/USRDIR
	@cp -f pkg/ICON0.PNG $(BUILD)/pkg/ICON0.PNG 2>/dev/null || true
	@if command -v sprx >/dev/null 2>&1; then sprx $(TARGET).elf; fi
	@if command -v fself.py >/dev/null 2>&1; then \
		fself.py -n $(TARGET).elf $(BUILD)/pkg/USRDIR/EBOOT.BIN; \
	elif command -v make_fself >/dev/null 2>&1; then \
		make_fself $(TARGET).elf $(BUILD)/pkg/USRDIR/EBOOT.BIN; \
	else \
		make_self_npdrm $(TARGET).elf $(BUILD)/pkg/USRDIR/EBOOT.BIN $(CONTENTID); \
	fi
	@sfo.py --title "$(TITLE)" --appid "$(APPID)" -f $(PS3DEV)/bin/sfo.xml $(BUILD)/pkg/PARAM.SFO
	@pkg.py --contentid $(CONTENTID) $(BUILD)/pkg/ $(TARGET).pkg

clean:
	@rm -rf $(BUILD) $(TARGET).elf $(TARGET).self $(TARGET).fake.self $(TARGET).pkg
