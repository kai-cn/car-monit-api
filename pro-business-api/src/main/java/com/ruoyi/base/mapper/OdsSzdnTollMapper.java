package com.ruoyi.base.mapper;

import com.baomidou.mybatisplus.core.mapper.BaseMapper;
import com.ruoyi.base.domain.OdsSzdnToll;
import org.springframework.stereotype.Repository;

import java.util.List;

/**
 * 收费站基础信息Mapper接口
 *
 * @author ruoyi
 * @date 2025-08-29
 */
@Repository
public interface OdsSzdnTollMapper extends BaseMapper<OdsSzdnToll> {
    /**
     * 查询收费站基础信息
     *
     * @param id 收费站基础信息ID
     * @return 收费站基础信息
     */
    OdsSzdnToll selectOdsSzdnTollById(Integer id);

    /**
     * 查询收费站基础信息列表
     *
     * @param odsSzdnToll 收费站基础信息
     * @return 收费站基础信息集合
     */
    List<OdsSzdnToll> selectOdsSzdnTollList(OdsSzdnToll odsSzdnToll);
}
