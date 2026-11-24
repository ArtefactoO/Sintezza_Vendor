local addonName, ns = ...
local Text = ns.Text
local vendor = { addonName = addonName }
ns.vendor = vendor

local function Public(value, kind)
    if issecretvalue and issecretvalue(value) then return end
    if type(value) == kind then return value end
end
ns.Public = Public

function vendor:HasActiveMerchant()
    if not MerchantFrame or not MerchantFrame:IsVisible() then return false end
    local manager = C_PlayerInteractionManager
    local merchant = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.Merchant
    return merchant ~= nil and manager and manager.IsInteractingWithNpcOfType
        and Public(manager.IsInteractingWithNpcOfType(merchant), "boolean") == true
end

function vendor:CanInteract()
    if InCombatLockdown() or not self:HasActiveMerchant() then return false end
    local cursor = GetCursorInfo()
    return not (issecretvalue and issecretvalue(cursor)) and cursor == nil
        and not SpellIsTargeting() and not (InRepairMode and InRepairMode())
end

function vendor:CanUseSale()
    return self:CanInteract() and Public(MerchantFrame.selectedTab, "number") == 1
end

function vendor:SelectNativeBuyTab()
    local tab = MerchantFrame and MerchantFrameTab1
    if tab and not InCombatLockdown() and MerchantFrame.selectedTab ~= 1 then
        local click = tab:GetScript("OnClick")
        if click then click(tab, "LeftButton") end
    end
end

local function ReadEquipmentSetItems()
    -- GetItemLocations can crash on Forever. Match saved equipment by item ID.
    local itemsByID = { complete = false }
    local api = C_EquipmentSet
    if not (api and api.GetEquipmentSetIDs and api.GetItemIDs) then return itemsByID end
    local setIDs = Public(api.GetEquipmentSetIDs(), "table")
    if not setIDs then return itemsByID end
    itemsByID.complete = true
    for _, setID in pairs(setIDs) do
        local itemIDs = Public(setID, "number") and Public(api.GetItemIDs(setID), "table")
        if not itemIDs then
            itemsByID.complete = false
        else
            for _, itemID in pairs(itemIDs) do
                if issecretvalue and issecretvalue(itemID) then
                    itemsByID.complete = false
                elseif type(itemID) == "number" and itemID > 0 then
                    itemsByID[itemID] = true
                end
            end
        end
    end
    return itemsByID
end

function vendor:GetBagItem(bag, slot, setItems)
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if not Public(info, "table") then return end
    local link = Public(info.hyperlink, "string")
    local itemID = Public(info.itemID, "number")
    local count = Public(info.stackCount, "number")
    if not link or not itemID or not count or count < 1 then return end

    local name, _, quality, level, _, _, _, _, equipLoc, _, price, classID, subclassID, bindType, _, _, reagent =
        C_Item.GetItemInfo(link)
    name = Public(name, "string")
    quality = Public(quality, "number")
    if not name or not quality then return end

    local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
    local guid = Public(C_Item.GetItemGUID(location), "string")
    setItems = setItems or ReadEquipmentSetItems()
    local inSet = setItems[itemID] == true
    if C_Container.GetContainerItemEquipmentSetInfo then
        local slotInSet = C_Container.GetContainerItemEquipmentSetInfo(bag, slot)
        inSet = inSet or Public(slotInSet, "boolean") == true
    end
    if not inSet and not setItems.complete then inSet = nil end
    equipLoc = Public(equipLoc, "string")
    price = Public(price, "number")
    local levelForItem = Public(C_Item.GetCurrentItemLevel(location), "number") or Public(level, "number")
    return {
        bag = bag, slot = slot, guid = guid, link = link, itemID = itemID, count = count,
        name = name, quality = quality, itemLevel = levelForItem, equipLoc = equipLoc,
        texture = Public(info.iconFileID, "number"),
        value = price and price * count,
        bound = Public(info.isBound, "boolean"),
        locked = Public(info.isLocked, "boolean") ~= false,
        noValue = Public(info.hasNoValue, "boolean"),
        equipmentSet = inSet,
        classID = Public(classID, "number"), subclassID = Public(subclassID, "number"),
        bindType = Public(bindType, "number"), reagent = Public(reagent, "boolean"),
    }
end

function vendor:BagItems()
    local items = {}
    local setItems = ReadEquipmentSetItems()
    for bag = 0, NUM_BAG_SLOTS do
        local slots = Public(C_Container.GetContainerNumSlots(bag), "number") or 0
        for slot = 1, slots do
            local item = self:GetBagItem(bag, slot, setItems)
            if item then
                item.key = bag .. ":" .. slot
                items[#items + 1] = item
            end
        end
    end
    return items
end

function vendor:IsExcluded(itemID)
    return self.blacklist and (self.blacklist[itemID] or self.blacklist[tostring(itemID)]) and true or false
end

function vendor:ToggleExcluded(itemID)
    self:SetExcluded(itemID, not self:IsExcluded(itemID))
end

function vendor:SetExcluded(itemID, excluded)
    if not self.blacklist or type(itemID) ~= "number" then return end
    if self.character then
        self.character.professionToolOverrides = self.character.professionToolOverrides or {}
        self.character.professionToolOverrides[itemID] = not excluded and true or nil
        self.character.professionToolOverrides[tostring(itemID)] = nil
    end
    self.blacklist[tostring(itemID)] = nil
    self.blacklist[itemID] = excluded and true or nil
    self:RefreshMerchantWindow()
    self:RefreshLootReview(true)
    self:RefreshExclusions()
end

local professionToolIDs = {
    [2901] = true, [5956] = true, [6219] = true, [7005] = true,
    [6256] = true, [12225] = true,
    [6218] = true, [6339] = true, [11130] = true, [11145] = true, [16207] = true,
}

function vendor:IsProfessionTool(item)
    if item.reagent ~= false then return false end
    if professionToolIDs[item.itemID] then return true end
    if item.equipLoc == "INVTYPE_PROFESSION_TOOL" or item.equipLoc == "INVTYPE_PROFESSION_GEAR" then return true end
    local classes, weapons = Enum and Enum.ItemClass, Enum and Enum.ItemWeaponSubclass
    return classes and weapons and weapons.Fishingpole and item.classID == classes.Weapon
        and item.subclassID == weapons.Fishingpole or false
end

function vendor:ScanProfessionTools()
    if not self.character or not self.blacklist or InCombatLockdown() then return end
    local overrides = self.character.professionToolOverrides
    if type(overrides) ~= "table" then overrides = {}; self.character.professionToolOverrides = overrides end
    local complete, changed, pending = true, false, {}
    self.professionToolPending = pending
    for bag = 0, NUM_BAG_SLOTS do
        local slots = Public(C_Container.GetContainerNumSlots(bag), "number")
        if not slots then complete = false else
            for slot = 1, slots do
                local info = Public(C_Container.GetContainerItemInfo(bag, slot), "table")
                if info then
                    local id, link = Public(info.itemID, "number"), Public(info.hyperlink, "string")
                    local item
                    if id and C_Item.GetItemInfoInstant then
                        local instantID, _, _, equipLoc, _, classID, subclassID = C_Item.GetItemInfoInstant(id)
                        instantID, equipLoc = Public(instantID, "number"), Public(equipLoc, "string")
                        classID, subclassID = Public(classID, "number"), Public(subclassID, "number")
                        local possible = professionToolIDs[id] or equipLoc == "INVTYPE_PROFESSION_TOOL"
                            or equipLoc == "INVTYPE_PROFESSION_GEAR"
                            or (Enum and Enum.ItemClass and Enum.ItemWeaponSubclass and classID == Enum.ItemClass.Weapon
                                and subclassID == Enum.ItemWeaponSubclass.Fishingpole)
                        if not instantID or not equipLoc or not classID or not subclassID then
                            complete, pending[id] = false, true
                            C_Item.GetItemInfo(id)
                        elseif possible then
                            pending[id] = true
                            local name, itemLink, _, _, _, _, _, _, _, _, _, _, _, _, _, _, reagent = C_Item.GetItemInfo(link or id)
                            if not Public(name, "string") or Public(reagent, "boolean") == nil then
                                complete, pending[id] = false, true
                            else
                                pending[id] = nil
                                item = { itemID = id, link = link or Public(itemLink, "string"), reagent = reagent,
                                    equipLoc = equipLoc, classID = classID, subclassID = subclassID }
                            end
                        end
                    elseif id then
                        item = self:GetBagItem(bag, slot)
                        if not item or item.reagent == nil then complete, pending[id] = false, true end
                    else
                        complete = false
                    end
                    if item and item.link and self:IsProfessionTool(item) and not self:IsExcluded(item.itemID)
                        and not overrides[item.itemID] and not overrides[tostring(item.itemID)] then
                        self.blacklist[item.itemID] = true
                        changed = true
                        if DEFAULT_CHAT_FRAME then
                            DEFAULT_CHAT_FRAME:AddMessage("Sintezza Vendor: " .. Text("Added to exclusions: ", "Добавлено в исключения: ") .. item.link)
                        end
                    end
                end
            end
        end
    end
    if complete then self.character.professionToolsInitialized = true end
    if changed then
        self:RefreshExclusions()
        self:RefreshLootReview(true)
        self:RefreshMerchantWindow()
    end
end

local function KnownBound(item)
    if item.bound == false then return false end
    if item.bound == nil then return true end
    if not (C_TooltipInfo and C_TooltipInfo.GetBagItem) then return true end
    local data = Public(C_TooltipInfo.GetBagItem(item.bag, item.slot), "table")
    local lines = data and Public(data.lines, "table")
    if not lines then return true end
    for _, line in ipairs(lines) do
        local info = Public(line, "table")
        local text = info and Public(info.leftText, "string")
        if text and (text == ITEM_SPELL_KNOWN or text == SPELL_KNOWN
            or text == "Already known" or text == "Уже известно") then return true end
    end
    return false
end

function vendor:CanSellItem(item, allowReagent)
    if not item.guid or not item.equipLoc or item.locked then
        return false, Text("Item data is unavailable or the stack is locked.", "Данные недоступны или стопка заблокирована.")
    end
    if item.noValue == nil or not item.value then
        return false, Text("Vendor price is unavailable.", "Цена торговца недоступна.")
    end
    if item.noValue or item.value <= 0 then
        return false, Text("The vendor does not pay for this item.", "Торговец не платит за этот предмет.")
    end
    local protectedSet = self.profile.protectEquipmentSets ~= false
        and (item.equipmentSet == true or (item.equipLoc ~= "" and item.equipmentSet == nil))
    if item.reagent == nil then
        return false, Text("Crafting material data is unavailable.", "Данные о материале для профессий недоступны.")
    end
    if item.reagent and (not allowReagent or self.profile.protectCraftingReagents == true) then
        return false, Text("Crafting material is protected.", "Материал для профессий защищен.")
    end
    if protectedSet then
        return false, item.equipmentSet == nil
            and Text("Equipment set data is unavailable.", "Данные комплектов экипировки недоступны.")
            or Text("Item belongs to a protected equipment set.", "Предмет входит в защищенный комплект экипировки.")
    end
    if item.quality >= 6 or item.classID == nil
        or item.classID == Enum.ItemClass.Profession
        or item.equipLoc == "INVTYPE_PROFESSION_TOOL" or item.equipLoc == "INVTYPE_PROFESSION_GEAR" then
        return false, Text("Protected item.", "Предмет защищен от продажи.")
    end
    if self.profile.protectKnownBoundItems and KnownBound(item) then
        return false, Text("Known bound items are protected.", "Изученные привязанные предметы защищены.")
    end
    if self:IsExcluded(item.itemID) then
        return false, Text("Excluded in your Vendor profile.", "Предмет исключен в профиле Vendor.")
    end
    local overrides = self.character and self.character.professionToolOverrides
    if self:IsProfessionTool(item) and not (overrides and (overrides[item.itemID] or overrides[tostring(item.itemID)])) then
        return false, Text("Profession tool is protected.", "Инструмент профессии защищен от продажи.")
    end
    local binding = self.profile.sellBindingFilter
    if binding == "boe" and (item.bindType ~= 2 or item.bound ~= false)
        or binding == "sb" and item.bound ~= true then
        return false, Text("Excluded by your binding filter.", "Предмет исключен фильтром привязки.")
    end
    return true
end
