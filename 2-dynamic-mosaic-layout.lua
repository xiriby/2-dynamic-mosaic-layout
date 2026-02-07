local FileChooser = require("ui/widget/filechooser")
local BookList = require("ui/widget/booklist")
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

-- Store layout per path globally
local path_layouts = {}

local orig_BookList_init = BookList.init

function BookList:init()
    orig_BookList_init(self)
    
    local orig_recalculateDimen = self._recalculateDimen
    local orig_updateItems = self.updateItems
    
    self._recalculateDimen = function(this, ...)
        -- Save current position
        local current_idx = 1
        if this.itemnumber and this.itemnumber > 0 then
            current_idx = this.itemnumber
        elseif this.page and this.perpage and this.perpage > 0 then
            current_idx = (this.page - 1) * this.perpage + 1
        end
        
        -- Check if we have a stored layout for current path
        if this.path and path_layouts[this.path] then
            local layout = path_layouts[this.path]
            this.nb_cols = layout.cols
            this.nb_rows = layout.rows
            this.perpage = layout.cols * layout.rows
            this.nb_cols_portrait = layout.cols
            this.nb_rows_portrait = layout.rows
            this.nb_cols_landscape = layout.cols
            this.nb_rows_landscape = layout.rows
        end
        
        -- Call original
        local res = orig_recalculateDimen(this, ...)
        
        -- Re-apply after original call (in case it overwrites)
        if this.path and path_layouts[this.path] then
            local layout = path_layouts[this.path]
            this.nb_cols = layout.cols
            this.nb_rows = layout.rows
            this.perpage = layout.cols * layout.rows
            this.nb_cols_portrait = layout.cols
            this.nb_rows_portrait = layout.rows
            this.nb_cols_landscape = layout.cols
            this.nb_rows_landscape = layout.rows
            
            -- Update physical dimensions
            if this.others_height then
                local item_margin = this.item_margin or 10
                this.item_height = math.floor((this.inner_dimen.h - this.others_height - (1+this.nb_rows)*item_margin) / this.nb_rows)
                this.item_width = math.floor((this.inner_dimen.w - (1+this.nb_cols)*item_margin) / this.nb_cols)
                if this.item_dimen then
                    this.item_dimen.w = this.item_width
                    this.item_dimen.h = this.item_height
                end
            end
            
            -- Recalculate pagination
            if this.item_table then
                this.page_num = math.ceil(#this.item_table / this.perpage)
                this.page = math.ceil(current_idx / this.perpage)
                if this.page > this.page_num then 
                    this.page = math.max(1, this.page_num) 
                end
            end
        end
        
        return res
    end
    
    -- Override updateItems to ensure proper page calculation
    self.updateItems = function(this, select_number, no_recalculate_dimen)
        -- Apply layout before updating if available
        if this.path and path_layouts[this.path] then
            local layout = path_layouts[this.path]
            this.nb_cols = layout.cols
            this.nb_rows = layout.rows
            this.perpage = layout.cols * layout.rows
            this.nb_cols_portrait = layout.cols
            this.nb_rows_portrait = layout.rows
            this.nb_cols_landscape = layout.cols
            this.nb_rows_landscape = layout.rows
        end
        
        -- Call original updateItems
        return orig_updateItems(this, select_number, no_recalculate_dimen)
    end
end

local orig_FileChooser_init = FileChooser.init

function FileChooser:init()
    orig_FileChooser_init(self)
    
    local orig_genItemTableFromPath = self.genItemTableFromPath
    local orig_switchItemTable = self.switchItemTable
    
    -- Function to calculate layout based on item_table
    local function calculateLayout(item_table, portrait_mode, screen_w, screen_h)
        -- Detect Home Screen
        local is_home = true
        if item_table then
            for _, item in ipairs(item_table) do
                if item.text == ".." or item.is_go_up then
                    is_home = false
                    break
                end
            end
        end

        -- Count items
        local count = 0
        if item_table then
            for _, item in ipairs(item_table) do
                if item.text ~= ".." and not item.is_go_up then
                    count = count + 1
                end
            end
        end

        -- Determine Layout
        local cols, rows
        if is_home then
            if portrait_mode or (screen_w and screen_h and screen_w <= screen_h) then
                cols, rows = home_cols_portrait, home_rows_portrait
            else
                cols, rows = home_cols_landscape, home_rows_landscape
            end
        else
            if count < 4 then cols, rows = 2, 2
            elseif count < 6 then cols, rows = 3, 2
            elseif count < 9 then cols, rows = 3, 3
            elseif count < 12 then cols, rows = 4, 3
            elseif count < 16 then cols, rows = 4, 4
            elseif count < 20 then cols, rows = 5, 4
            else cols, rows = 5, 5 end
            
            if cols > max_cols then cols = max_cols end
            if rows > max_rows then rows = max_rows end
        end
        
        return cols, rows
    end
    
    -- Override genItemTableFromPath to store layout
    self.genItemTableFromPath = function(this, path)
        local item_table = orig_genItemTableFromPath(this, path)
        
        -- Calculate and store layout for this path
        local cols, rows = calculateLayout(item_table, this.portrait_mode, this.screen_w, this.screen_h)
        path_layouts[path] = {cols = cols, rows = rows}
        
        return item_table
    end
    
    -- Override switchItemTable to apply layout before switching
    self.switchItemTable = function(this, new_title, new_item_table, select_number, itemmatch, subtitle)
        -- Apply layout BEFORE calling original switchItemTable
        if this.path and path_layouts[this.path] then
            local layout = path_layouts[this.path]
            this.nb_cols = layout.cols
            this.nb_rows = layout.rows
            this.perpage = layout.cols * layout.rows
            this.nb_cols_portrait = layout.cols
            this.nb_rows_portrait = layout.rows
            this.nb_cols_landscape = layout.cols
            this.nb_rows_landscape = layout.rows
        end
        
        -- Call original
        return orig_switchItemTable(this, new_title, new_item_table, select_number, itemmatch, subtitle)
    end
end
