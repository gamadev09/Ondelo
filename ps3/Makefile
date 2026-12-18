# Ondelo PS3 Receiver — PSL1GHT Native Homebrew Makefile
# Builds Ondelo-ps3.pkg via: make pkg

.SUFFIXES:
ifeq ($(strip $(PSL1GHT)),)
$(error "Please set PSL1GHT in your environment. export PSL1GHT=<path to>/psl1ght")
endif

include $(PSL1GHT)/ppu_rules

TARGET      := Ondelo-ps3
BUILD       := build
SOURCES     := source
INCLUDES    := source
DATA        :=
TITLE       := Ondelo
APPID       := ONDL00001
CONTENTID   := UP0001-$(APPID)_00-ONDELOPS3REC0001
PKGFILES    := pkg

CFLAGS      := -g -O2 -Wall -mcpu=cell $(MACHDEP) $(INCLUDE)
CXXFLAGS    := $(CFLAGS)
LDFLAGS     := $(MACHDEP) -Wl,-Map,$(notdir $@).map
LIBS        := -lnet -lsysutil -laudio -lrsx -lgcm_sys -lio -lsysmodule -lrt -llv2 -lm

ifneq ($(BUILD),$(notdir $(CURDIR)))

export OUTPUT   := $(CURDIR)/$(TARGET)
export VPATH    := $(foreach dir,$(SOURCES),$(CURDIR)/$(dir))
export DEPSDIR  := $(CURDIR)/$(BUILD)

CFILES      := $(foreach dir,$(SOURCES),$(notdir $(wildcard $(dir)/*.c)))
OFILES      := $(CFILES:.c=.o)

export INCLUDE := $(foreach dir,$(INCLUDES),-I$(CURDIR)/$(dir)) \
                  $(foreach dir,$(LIBDIRS),-I$(dir)/include) \
                  -I$(CURDIR)/$(BUILD)

export LIBPATHS := $(foreach dir,$(LIBDIRS),-L$(dir)/lib)

.PHONY: $(BUILD) clean pkg

$(BUILD):
	@[ -d $@ ] || mkdir -p $@
	@$(MAKE) --no-print-directory -C $(BUILD) -f $(CURDIR)/Makefile

clean:
	@echo clean ...
	@rm -fr $(BUILD) $(TARGET).elf $(TARGET).self $(TARGET).fake.self $(TARGET).pkg

pkg: $(BUILD)
	@mkdir -p $(BUILD)/pkg/USRDIR
	@cp -f $(PKGFILES)/ICON0.PNG $(BUILD)/pkg/ICON0.PNG 2>/dev/null || true
	@$(MAKE_SELF_NPDRM) $(OUTPUT).elf $(BUILD)/pkg/USRDIR/EBOOT.BIN $(CONTENTID)
	@$(SFO) --title "$(TITLE)" --appid "$(APPID)" -f $(PSL1GHT)/bin/sfo.xml $(BUILD)/pkg/PARAM.SFO
	@$(PKG) --contentid $(CONTENTID) $(BUILD)/pkg/ $(OUTPUT).pkg

else

DEPENDS := $(OFILES:.o=.d)

$(OUTPUT).elf: $(OFILES)

-include $(DEPENDS)

endif
