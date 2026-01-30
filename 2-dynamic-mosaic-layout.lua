local FileChooser = require("ui/widget/filechooser")
local Device = require("device")

-- Don't edit the "items per page in portrait mode" or "items per page in landscape mode" in KOReader while using this patch.

-- stylua: ignore start
--========================== [[Edit your preferences here]] ======================

-- Home Screen Layout Settings:
local home_cols_portrait = 4
local home_rows_portrait = 3

local home_cols_landscape = 4
local home_rows_landscape = 3

-- Folder Settings (Dynamic Folders) - Maximum Limits:
-- If you set this to 3,3 the layout will never exceed that, even in large folders.
local max_cols = 5
local max_rows = 5

--================================================================================
-- stylua: ignore end

local orig_init = FileChooser.init

function FileChooser:init()
    orig_init(self)
    
    local orig_recalculateDimen = self._recalculateDimen
    
    self._recalculateDimen = function(this, ...)
        -- 1. Save current item index to prevent page jumping
        local current_idx = 1
        if this.itemnumber and this.itemnumber > 0 then
            current_idx = this.itemnumber
        elseif this.page and this.perpage then
            current_idx = (this.page - 1) * this.perpage + 1
        end

        -- 2. Detect Home Screen (Based on absence of ".." back button)
        local is_home = true
        if this.item_table then
            for _, item in ipairs(this.item_table) do
                if item.text == ".." or item.is_go_up then
                    is_home = false
                    break
                end
            end
        end

        -- 3. Count books in the current folder (excluding parent directory item)
        local count = 0
        if this.item_table then
            for _, item in ipairs(this.item_table) do
                if item.text ~= ".." and not item.is_go_up then
                    count = count + 1
                end
            end
        end

        -- 4. Determine Layout
        local cols, rows
        if is_home then
            -- Use Home Screen preferences (Portrait/Landscape)
            if this.portrait_mode or (this.screen_w <= this.screen_h) then
                cols, rows = home_cols_portrait, home_rows_portrait
            else
                cols, rows = home_cols_landscape, home_rows_landscape
            end
        else
            -- Dynamic logic based on book count
            if count < 4 then cols, rows = 2, 2
            elseif count < 6 then cols, rows = 3, 2
            elseif count < 9 then cols, rows = 3, 3
            elseif count < 12 then cols, rows = 4, 3
            elseif count < 16 then cols, rows = 4, 4
            elseif count < 20 then cols, rows = 5, 4
            else cols, rows = 5, 5 end
            
            -- Enforce User Preference Limits (If logic exceeds max, use max)
            if cols > max_cols then cols = max_cols end
            if rows > max_rows then rows = max_rows end
        end

        -- 5. Force values onto the system variables
        this.nb_cols = cols
        this.nb_rows = rows
        this.perpage = cols * rows
        
        if this.portrait_mode then
            this.nb_cols_portrait = cols
            this.nb_rows_portrait = rows
        else
            this.nb_cols_landscape = cols
            this.nb_rows_landscape = rows
        end

        -- 6. Execute original KOReader dimension calculation
        local res = orig_recalculateDimen(this, ...)

        -- 7. Update physical dimensions to prevent "layout memory" from previous folders
        if this.others_height then
            local item_margin = this.item_margin or 10
            this.item_height = math.floor((this.inner_dimen.h - this.others_height - (1+this.nb_rows)*item_margin) / this.nb_rows)
            this.item_width = math.floor((this.inner_dimen.w - (1+this.nb_cols)*item_margin) / this.nb_cols)
            if this.item_dimen then
                this.item_dimen.w = this.item_width
                this.item_dimen.h = this.item_height
            end
        end

        -- 8. Recalculate current page based on the saved index
        this.page_num = math.ceil(#this.item_table / this.perpage)
        this.page = math.ceil(current_idx / this.perpage)
        if this.page > this.page_num then this.page = math.max(1, this.page_num) end

        return res
    end
end